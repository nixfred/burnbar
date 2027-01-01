# Security and privacy

Burn Bar is an unsandboxed Omarchy shell plugin. Installing it means trusting
the QML and Python in this repository with the permissions of your graphical
desktop session. Review the source and the commit you intend to install.

## Read this part

**Burn Bar reads your AI coding transcripts.** To count tokens it opens every
file under:

- `~/.claude/projects/**/*.jsonl`: your complete Claude Code conversations
- `~/.grok/sessions/**/updates.jsonl` and `~/.grok/logs/unified.jsonl`: Grok Build/CLI session updates and billing snapshots
- `~/.grok/agent-host/sessions/*/usage.json`: per-turn Grok token counts, no conversation text
- `~/.config/Grok Bot/sand-client-persistence` (`GROK_BOT_STORE` overrides): the Grok Bot desktop app store, read for its `weekly-usage.cache` slice (weekly quota percent, reset time, and plan name)
- `~/.codex/sessions/**/rollout-*.jsonl`: your complete Codex sessions
- `~/.zcode/cli/rollout/model-io-*.jsonl`: your complete Zcode model input/output
  records, prompts included
- `~/.gemini/antigravity-cli/brain/*/.system_generated/logs/transcript.jsonl` (`AGY_DIR` overrides `~/.gemini/antigravity-cli`): your complete Google Antigravity CLI session transcripts
- `~/.local/share/opencode/opencode.db` (respecting `XDG_DATA_HOME`): OpenCode's local SQLite session database, opened strictly read-only (`?mode=ro`, `PRAGMA query_only = ON`, never `?immutable=1`), querying only `session_message` (or legacy `message` when `session_message` is absent/empty) via `json_extract(...)` for `opencode-go` assistant timestamps, token counts, and model IDs — never selecting `data`, `part`, or `credential`

It also reads `~/.local/state/omarchy/agents/usage/` (`claude.json`, `codex.json`,
`agy.json`) for plan limits, tier, and Antigravity's signed-in account display name,
and `~/.local/state/omarchy/burnbar/local-usage.jsonl` (`BURNBAR_LOCAL_LEDGER`
overrides) if an external caller logs non-Ollama local or shared-box turns.

These files contain your prompts, the assistant's replies, and the contents of
files you worked on. There is no way to count per-turn tokens without reading
them, because the token counts are interleaved with the conversation. If you
are not comfortable with a bar widget opening those files, do not install this.

**It also opens each tool's login file to read who is signed in**, so a card can
name the account it is measuring: `~/.claude.json` (only its `oauthAccount`
block), `~/.codex/auth.json` and `$GROK_HOME/auth.json` (default `~/.grok`).
Antigravity's signed-in display name (`accountName`) is read from
`~/.local/state/omarchy/agents/usage/agy.json` written by `omarchy-agent-usage-agy`;
Burn Bar never reads Google Antigravity OAuth tokens directly.
When `OPENCODE_GO_API_KEY` is not set in the environment or `~/.env`, Burn Bar
also checks `~/.local/share/opencode/auth.json` (`opencode-go.key`) read-only
with `O_NOFOLLOW | O_NONBLOCK`, regular-file, owner-UID, and size checks so it
can query OpenCode Go's usage API without scraping browser cookies; that key is
kept in memory for the `Authorization` header only.
The login files above also hold OAuth access and refresh tokens. Burn Bar parses the file,
takes one display field (the email, else a name; for Codex the claim inside the
ID token, which it decodes without verifying because it only labels a card), and
lets go of the rest. A token is never copied, logged, sent anywhere or written to
`history.json`, and the test suite fails if one appears in the output, the state
directory or stderr. The **Account names** switch in SETUP (`showAccounts`) hides
the label from the cards and tooltips; the collector still writes it to the
state files below.

**Burn Bar also logs in to another machine, but only when a compute GPU
exists and `localHost` is not this machine.** Intel integrated graphics does
not count. On a GPU-less laptop there is no Ollama ssh, no Ollama poll, and no
local lane. When the Ollama box is another host (a Jetson named `nano`, for
example) it gets there by running `ssh` as you, non-interactively
(`BatchMode=yes`), every poll. On that box it reads sysfs and `/proc`, reads
the `ollama-meter` journal, and, when you press **Load & keep warm**, runs
`sudo -n /usr/local/bin/ollama-prepare.sh` to drop the page cache. If your
account there cannot sudo without a password the load simply skips that
step. Nothing is written on that box by the widget; `nano/install.sh` is the
one thing that installs anything, and it is run by hand.

**The meter on that box sees every Ollama request.** `nano/ollama-meter.py`
is a reverse proxy on Ollama's public port. It forwards bodies unchanged and
keeps only the tail of each response long enough to read two integers off
it; what it writes to the journal is the path, the model name, the HTTP
status, the two token counts, the latency and the client address. Never the
prompt, never the reply. The journal line is the whole record.

## What it does with them

1. `bin/burnbar-collect` (Python 3, standard library only) reads each line and
   keeps: a timestamp, token counts split into input, cache write, output and
   cache read, the model name, and the opaque Claude `message.id`, OpenCode
   message id, or full Zcode `requestId` used to deduplicate records.
2. No prompt text, reply text, or file content from inside a conversation is
   extracted, stored, or displayed. The scan cache does key on the absolute
   transcript path, and Claude's transcript paths include the project
   directory name (see "Files it writes").
3. Results are bucketed by time and written to
   `~/.local/state/omarchy/burnbar/history.json`.
4. `Service.qml` watches that file; `BarWidget.qml` and `BurnPanel.qml` render it.

## What leaves your machine

Burn Bar has no telemetry, no update check, and no remote endpoint of its
own. Seven features can generate network traffic, and you should know all seven:

1. **Omarchy's usage collectors, which Burn Bar triggers.** Every
   `limitsRefreshSec` seconds (default 300), on panel open and on refresh,
   Burn Bar runs `omarchy-agent-usage-update --limits-only` for whichever of
   `claude`, `codex`, and `agy` are present on this machine (falling back to
   `/usr/share/omarchy/bin/omarchy-agent-usage-update --limits-only agy` when
   `omarchy-agent-usage-agy` lives under `/usr/share/omarchy/bin` rather than
   `OMARCHY_PATH`). That is Omarchy's own command, the same one the stock
   agents panel runs. Its Claude collector contacts **Anthropic's OAuth usage
   endpoint** with the sign-in Claude Code already saved on this machine; its
   Codex collector asks the Codex app-server over a local pipe (which may itself
   talk to OpenAI); its Antigravity collector (`omarchy-agent-usage-agy`)
   contacts **Google's Antigravity quota endpoint** using the sign-in
   Antigravity already saved. Burn Bar never reads, holds or sends those
   credentials itself. If you do not want this traffic, do not install Burn Bar;
   there is no setting that disables it, because without it the plan limits it
   shows would be hours stale.
2. **The local GPU box (Ollama or Strata)**, only when a compute GPU was detected
   and (for Ollama) `ollamaUrl` does not point at the same box as `hexUrl`.
   HTTP to `ollamaUrl` (default `http://127.0.0.1:11434`) or, on `localhost`,
   `strataUrl` (default `http://127.0.0.1:8080`) and, if `localHost` is another
   machine, ssh to that host (Ollama only). HTTP redirects are disabled and
   embedded URL credentials are rejected.
   The calls are:

   | Script | Channel | Purpose |
   |---|---|---|
   | `bin/burnbar-local-status` | Ollama: `GET /api/ps`, `GET /api/version` | Which models are resident, their size and `expires_at`; the Ollama version |
   | `bin/burnbar-local-status` | Strata (localhost): `GET /health`, then `GET /v1/status` (or `GET /v1/telemetry`) | Confirm `service == "strata"`, read loaded model, context, engine version, and authoritative in-flight state |
   | `bin/burnbar-local-status` | Local `/proc` + `nvidia-smi`/sysfs, or ssh `sh -s` snippet for remote Ollama | GPU load and clock, temperature, power rails, fan, memory; runner CPU ticks 200 ms apart |
   | `bin/burnbar-collect` | Ollama: `journalctl -u ollama-meter … --show-cursor -g 'meter ts='` (local or ssh) | The meter's lines since the last cursor; on a cold read that finds nothing, `systemctl show -p LoadState` to tell a quiet meter from a missing one |
   | `bin/burnbar-collect` | Strata (localhost): `GET /health`, then `GET /metrics?requests=all` (or `GET /v1/telemetry`) | Per-request finished token counts (`prompt_tokens`, `reused` cache hits, `output_tokens`), timestamp, and request ID only; never prompts or replies |
   | `bin/burnbar-local-control list` | Ollama: `GET /api/tags`, `GET /api/ps`; Strata: `GET /health` | Installed/configured and loaded model state, on panel open, refresh, and after each action |
   | `bin/burnbar-local-control load` | Ollama: `ollama-prepare.sh`, `POST /api/show`, `POST /api/generate`/`/api/embed`; Strata: `POST /load` (`{}`) | Load the model; no prompt is sent (`ollama-prepare.sh` is never run for Strata) |
   | `bin/burnbar-local-control unload` | Ollama: `POST /api/generate` (`keep_alive: 0`); Strata: `POST /unload` (`{}`) | Evict/unload the model (Strata refuses with HTTP 409 while a request is in flight) |

   When a local Strata server requires authentication, Burn Bar looks up the key
   in order: environment (`STRATA_API_KEY` or read-only `STRATA_TELEMETRY_KEY`),
   `~/.env`, and then Strata's own standard local launch state/presets
   (`$XDG_STATE_HOME/strata/last-run-*.json` → `$XDG_STATE_HOME/strata/launch/*.json`
   and `$XDG_CONFIG_HOME/strata/launch-presets/*.json`). Discovery is bound to
   the running instance: last-run records are followed only while their PID is
   alive, and scanned launch/preset files are used only when their port or
   model matches the server answering on `strataUrl`. Every file is opened
   read-only with `O_NOFOLLOW | O_NONBLOCK`, regular-file, owner-UID, and size
   checks. That matching stops stale or wrong-preset keys being sent by
   accident; it is not peer authentication. `GET /health` is an unauthenticated
   service-shape check, so a local process answering on `strataUrl` while
   Strata is down would be trusted with a discovered (or explicitly configured)
   key. `strataUrl` is loopback-only, so this trust is confined to local
   processes; if you run mutually untrusted local users on the same machine,
   treat anyone who can bind that port as able to receive the key.
   `strataUrl` must be loopback-only (`localhost` / `127.0.0.1` / `::1` / this
   host's own name). Local HTTP requests ignore environment proxy variables
   and never follow redirects. Keys are never stored in `shell.json`, passed on
   `argv`, logged, or written to state files, and are sent in an
   `Authorization: Bearer` header only after an unauthenticated `GET /health`
   confirms `"service": "strata"`. When read-only `STRATA_TELEMETRY_KEY` is set
   in the environment or `~/.env`, status and token metering use only that key
   with `GET /v1/telemetry` and do not discover or use a full API key; its
   `recent` slice is the last 12 finished requests Strata serves, so requests
   that finish beyond those between polls are not counted (versus up to 500
   on `GET /metrics?requests=all` with `STRATA_API_KEY`).
   Load and Unload always require `STRATA_API_KEY`.

3. **Kimi's API**, only when `KIMI_API_KEY` is set (in the environment or in
   `~/.env`). `bin/burnbar-collect` makes HTTPS `GET {KIMI_BASE_URL}/me`, by
   default `https://api.kimi.com/coding/v1/me`, about twice a day, for the plan
   tier and the email or nickname of the key's owner (the account named on the
   Kimi card); and `GET .../usages` about every four minutes for the quota (with
   a 5-minute backoff after empty or failed answers). The key goes in an
   `Authorization` header, never on a command line, and is never written to disk
   by Burn Bar.
4. **OpenCode Go's usage API**, only when an OpenCode Go API key is present in
   `OPENCODE_GO_API_KEY` (environment or `~/.env`) or read-only in
   `~/.local/share/opencode/auth.json` (`opencode-go.key`). `bin/burnbar-collect`
   makes HTTPS `GET https://opencode.ai/inference/go/v1/usage` about every four
   minutes for the rolling (5-hour), weekly (7-day), and monthly quota
   percentages and reset times (with a 5-minute backoff on transient errors,
   1-hour backoff on HTTP 401, and 6-hour backoff on HTTP 403 entitlement errors;
   editing the credential file clears backoff immediately). Redirects off
   `https://opencode.ai` are blocked, responses are capped at 256 KiB, requests
   honor standard system `HTTPS_PROXY` settings like `urllib` elsewhere, and the
   key is sent only in an `Authorization` header (never on argv, never logged,
   and never written to state files).
5. **A shared Ollama box (`hexUrl`)**, only when `hexUrl` (or `BURNBAR_HEX_URL`)
   is set (empty by default). From `bin/burnbar-collect`, with a 3-second
   timeout per request:
   - `GET {hexUrl}/api/ps` at most every 30 seconds for resident models, VRAM
     size, context length, and expiry
   - `GET {hexUrl}/api/tags` and `GET {hexUrl}/api/version` at most every 10
     minutes for installed model count, disk total, and Ollama version
   - `GET {hexUrl}/_meter/usage?window=MINUTES&buckets=24` at most every 30
     seconds while the box is online for all-client token counts, model split,
     and client split (plain Ollama returns 404 and the card falls back to
     this-machine counts)
   Leave `hexUrl` empty and Burn Bar makes no network requests for it.
6. **Other machines (`sources`)**, only when `sources` (or `BURNBAR_SOURCES`)
   names at least one host (empty by default). At most every 30 seconds per
   host, two minutes after a failure, `bin/burnbar-collect` runs
   `ssh -o BatchMode=yes -o ConnectTimeout=3 -- <host> python3 - --emit
   --window N --buckets N` and writes its own source to that process's stdin,
   so the remote runs exactly the code installed here. Nothing is installed
   there. What leaves this machine is the collector itself. What comes back is,
   per turn inside the window: a timestamp, token counts, the Claude
   `message.id` or Zcode `requestId`, the model name, and a 16-hex-digit
   SHA-256 prefix of the transcript path in place of the path. No prompt or
   reply text and no paths. The answer is capped at 8 MiB, parsed as JSON, and
   rebuilt field by field (bounded integers, strings truncated), and a
   malformed answer is dropped whole. Host names follow the `localHost` rule
   (one printable word, never starting with `-`, passed after `--`, at most 8
   hosts). A host that resolves to this machine is skipped.
   `--emit` itself reads only that machine's transcript stores and makes no
   network calls; it exits before the limits, Kimi, hex and Ollama code.

7. **Private quota sync**, only with a user-owned, private `peer.json` in
   the state directory. The service reads up to 32 KiB from the peer's
   `quota-share.json` once per minute using SSH with strict host verification,
   batch mode and forwarding disabled. This uses your existing SSH access.
   Only pair machines you trust. No new listener or login is installed.
   The export contains provider names, keyed account and window digests,
   percentages, measurement times and reset times. Local usage, transcripts,
   account labels and login credentials are excluded. Peer measurements are
   never exported again. A failed connection leaves only the last validated
   reading eligible until it expires.

The Ollama URL is validated (http/https with a host, no query or fragment)
before use, responses are capped at 1 MiB, model counts and string fields are
bounded, a model name that would need truncating is refused, and non-finite
JSON numbers are rejected. The ssh host is one printable word that cannot
start with `-`, passed after `--`, and every remote word is shell-quoted. If
Ollama is unreachable the lane reads OFFLINE; if only ssh fails the hardware
figures are withheld with the reason; the next poll simply runs on the next
timer tick.

## Files it writes

| Path | Contents |
|---|---|
| `~/.local/state/omarchy/burnbar/history.json` | Bucketed token totals, per-agent splits, model names, plan-limit percentages, shared-box fleet summary, and per subscription the label of the signed-in account (an email or a name, at most 80 printable characters) |
| `~/.local/state/omarchy/burnbar/quota-index.sqlite` | Rebuildable local index of quota samples and daily aggregates |
| `~/.local/state/omarchy/burnbar/quota-share.json`, `peer-cache.json` | Optional private quota export and latest remote measurements |
| `~/.local/state/omarchy/burnbar/scan-cache.json`, `scan-<source>.json`, `<source>.lock` | Per transcript file: size, mtime, byte offset, a 48-byte fingerprint of the bytes before that offset, the extracted numeric points (timestamp, counts, model name, Claude `message.id` or Zcode `requestId`), and for Codex the last cumulative counter. For OpenCode: `opencode.db`/WAL mtime+size signature and extracted numeric points (`opencode-go` only, no content). For the meter journal: the last cursor and the points |
| `~/.local/state/omarchy/burnbar/collect.lock` | Empty; held while a collector runs so two never race |
| `~/.local/state/omarchy/burnbar/kimi-plan.json` | Kimi's plan tier, the email or nickname of the key's owner from Kimi's `/me`, and when it was fetched |
| `~/.local/state/omarchy/burnbar/kimi-usage.json` | Cached Kimi quota windows from `/usages` and when they were measured |
| `~/.local/state/omarchy/burnbar/kimi-plan.tried`, `kimi-usage.tried` | Backoff timestamps written when a Kimi API call fails or returns empty so retries wait 5 minutes instead of firing every tick; removed once a request succeeds |
| `~/.local/state/omarchy/burnbar/opencode-usage.json` | Cached OpenCode Go quota windows from `/inference/go/v1/usage` and when they were measured |
| `~/.local/state/omarchy/burnbar/opencode-usage.tried` | Backoff metadata (timestamp, wait duration, HTTP status classification, credential file mtime; never any secret) written when an OpenCode Go API call fails or returns empty; removed once a request succeeds |
| `~/.local/state/omarchy/burnbar/limit-samples.jsonl` | Append-only timestamped plan-limit percentage samples (pruned after 63 days and thinned on rewrite) used to compute burn rate, projections, and burndown curves |
| `~/.local/state/omarchy/burnbar/pace-ack.json` | Written by `BarWidget.qml` when you click a pace-warning chip to dismiss it; stores the window key, reset timestamp, and acknowledged pace stage across shell restarts |
| `~/.local/state/omarchy/burnbar/hex-probe.json` | Cached `/api/ps`, `/api/tags`, `/api/version`, and `/_meter/usage` probe results for `hexUrl` (never stores prompts or replies) |
| `~/.local/state/omarchy/burnbar/sources.json` | Only with `sources` set: per host, when it was last asked and last answered, the last error, and its last answer (the per-turn points described under "What leaves your machine", with hashed session keys) |
| On each `sources` host: `~/.local/state/burnbar-source/scan-cache.json`, `collect.lock` | The same incremental scan cache and lock as above, for `--emit` runs, kept apart from any Burn Bar that box runs for its own bar |
| `~/.local/state/omarchy/burnbar/hex-samples.jsonl` | Append-only resident-memory and warm-model samples from `hexUrl` (trimmed when over 400 KB) used to plot box memory over time and count model swaps |

Each scan cache keys on absolute transcript paths, which include your project
directory names. It is written with your account's default permissions under
your own state directory and is never transmitted.

Burn Bar writes nothing inside its own plugin directory, and modifies no
Omarchy, Hyprland, or application configuration on this machine.

On the Ollama box, `nano/install.sh`, run by hand, once, installs
`/usr/local/lib/burnbar/ollama-meter.py`, `/etc/systemd/system/ollama-meter.service`,
`/etc/systemd/system/ollama.service.d/zz-burnbar.conf` (Ollama to
`127.0.0.1:11435`, `OLLAMA_NUM_PARALLEL=1`) and
`/etc/sysctl.d/90-burnbar-ollama.conf` (`vm.min_free_kbytes = 1048576`),
then restarts Ollama. The rollback is in the script's header.

## Processes it runs

Three scripts of its own, all `python3`, all as your user, all from the
plugin's own `bin/` directory, plus one Omarchy command:

- `omarchy-agent-usage-update --limits-only` for whichever of `claude`, `codex`,
  and `agy` are present (with a fallback to
  `/usr/share/omarchy/bin/omarchy-agent-usage-update --limits-only agy` when
  needed), every `limitsRefreshSec` seconds (default 300), on panel open, and on
  refresh. This is Omarchy's own collector, not Burn Bar's. It is what the stock
  agents panel runs, and it is the only thing that produces the Claude, Codex,
  and Antigravity plan-limit records Burn Bar reads. Its Claude collector
  contacts Anthropic's OAuth usage endpoint with the sign-in Claude Code already
  saved, its Codex collector asks the Codex app-server over a local pipe, and
  its Antigravity collector contacts Google's Antigravity quota endpoint with
  Antigravity's saved sign-in. Burn Bar never reads, holds or sends those
  credentials itself; if the command is not present the limits simply show their
  age. It is launched through `bash -c` under `setsid` so that the 60-second
  watchdog can terminate the whole process group, not just the wrapper. Burn Bar
  also reads (never writes) the collector's probe cache at
  `~/.cache/omarchy/agent-usage/claude-limits.json` for the time of the last
  successful measurement on older Omarchy builds.

Burn Bar's own scripts:

- `burnbar-collect` on the refresh timer. It takes bounded arguments from the
  service: two integers (window length and bucket count) clamped to fixed
  ranges, the ssh host (128 characters, after `--`), the meter unit name (64
  characters, shell-quoted into the remote command), the local runtime mode
  (`auto`, `ollama`, `strata`), the optional `strataUrl` (256 characters,
  http/https only, localhost only), the optional `ollamaUrl` (256 characters,
  http/https only, used by the collector's auto-detection), and the optional `hexUrl`
  (256 characters, http/https only). It reads local transcripts, usage records,
  OpenCode's local SQLite metadata (`opencode.db`), the Grok Bot store, and
  `local-usage.jsonl`; runs `journalctl` (locally or over `ssh` to a remote
  Ollama box, plus `systemctl show` on a cold empty read) when metering Ollama,
  or reads per-request token counts from local Strata (`GET /health` +
  `GET /metrics?requests=all` or `GET /v1/telemetry`) when metering Strata;
  makes HTTPS `GET` requests to Kimi's `/me` and
  `/usages` endpoints when `KIMI_API_KEY` is configured; makes HTTPS `GET`
  requests to `https://opencode.ai/inference/go/v1/usage` when an OpenCode Go
  API key is configured (`OPENCODE_GO_API_KEY` or `~/.local/share/opencode/auth.json`);
  and makes HTTP `GET`
  requests to `hexUrl` (`/api/ps`, `/api/tags`, `/api/version`, `/_meter/usage`)
  when `hexUrl` is set; and runs `ssh <host> python3 - --emit` for each host in
  `sources` (up to 8 aliases, the same 128-character, no-leading-`-` rule),
  all in parallel with a shared 15-second timeout.
  A run that exceeds 75 seconds is killed by a watchdog.
- `burnbar-local-status` on the local poll timer: bounded HTTP calls to Ollama
  and/or local Strata plus local GPU/CPU reads (or one `ssh` `sh -s` snippet
  for a remote Ollama box) that only read files. A run over 15 seconds is killed.
- `burnbar-local-control list` when the cockpit opens, on refresh, and after
  each action; `load` or `unload` only when you press **Load & keep warm** /
  **Load** or **Unload**, with the model name from the server. For Ollama, a
  load first runs `sudo -n /usr/local/bin/ollama-prepare.sh` (locally or over
  ssh); a refusal is reported and the load goes ahead. Strata skips
  `ollama-prepare.sh` and calls `POST /load` or `POST /unload` directly. A list
  over 15 seconds or an action over 3 minutes is killed.

## Reporting

Open an issue at https://github.com/nixfred/burnbar/issues. For anything you
believe is sensitive, say so in the issue without including the sensitive
detail and a private channel will be arranged.

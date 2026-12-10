# Installing ollama-meter on a shared Ollama host

**Why.** Ollama does not persist per-request token counts, so a shared Ollama
box cannot report how much capacity each model or client consumes. Burn Bar's
shared Ollama card can show totals, per-model and per-client breakdowns,
tokens/sec, and in-flight requests when `ollama-meter` sits in front of Ollama.

`nano/ollama-meter.py` is a single-file, Python 3 standard library reverse
proxy. It forwards every request and streaming response unchanged, reads only
the token counts from each reply, never stores prompt or reply text, and serves
`GET /_meter/usage` directly from memory and its local JSONL log.

**How it is served.** The host serves directly on its LAN or tailnet address on
port `11434`, while Ollama moves to loopback (`127.0.0.1:11435`). Existing
clients keep connecting directly to `http://<ollama-host>:11434` (or whatever
TLS listener the host runs in front of it); nothing changes on the client side.

## Installation steps (on the Ollama host)

1. Install the proxy script (single file, Python 3 standard library only):

   ```bash
   sudo install -D -m 644 nano/ollama-meter.py /usr/local/lib/burnbar/ollama-meter.py
   ```

2. Install the systemd unit:

   ```bash
   sudo install -m 644 hex/ollama-meter.service /etc/systemd/system/ollama-meter.service
   ```

   By default `ollama-meter.service` binds `0.0.0.0:11434`. To restrict it to a
   specific LAN or tailnet interface address, add a drop-in with
   `sudo systemctl edit ollama-meter` and set `Environment=METER_LISTEN=<host-ip>:11434`
   (IPv6 literals use bracketed form, e.g. `[::1]:11434`).

3. Move Ollama to loopback in its systemd override (`sudo systemctl edit ollama`):

   ```ini
   [Service]
   Environment="OLLAMA_HOST=127.0.0.1:11435"
   ```

   Keep all existing Ollama settings (models path, keep-alive, concurrency, GPU
   environment variables).

4. Reload systemd, restart Ollama, and start the meter:

   ```bash
   sudo systemctl daemon-reload
   sudo systemctl restart ollama
   sudo systemctl enable --now ollama-meter
   ```

## Verification

```bash
curl -s http://<ollama-host>:11434/api/version
curl -s 'http://<ollama-host>:11434/_meter/usage?window=60&buckets=6'
```

`/api/version` should answer as before through the meter, and `/_meter/usage`
should return a JSON object starting with `{"v": 1, ...}`. Point Burn Bar's
shared Ollama URL setting at `http://<ollama-host>:11434` (or your host's
direct HTTPS endpoint) and it will pick up `/_meter/usage` automatically.

## Rollback

```bash
sudo systemctl disable --now ollama-meter
```

Restore `OLLAMA_HOST` in Ollama's systemd override, then run
`sudo systemctl daemon-reload && sudo systemctl restart ollama`.

## Operational notes

- **Client attribution:** Clients are identified by their peer IP address.
  Forwarding headers (`Tailscale-User-Login`, `X-Forwarded-For`) are honored
  only when the TCP peer is a trusted proxy (`127.0.0.1` and `::1` by default;
  add proxy IPs via comma-separated `METER_TRUSTED_PROXIES`).
- **Streaming and limits:** Responses stream chunk by chunk with a 10-minute
  upstream idle timeout (`UPSTREAM_TIMEOUT`) to cover slow model loads. Client
  sockets use a bounded timeout (`METER_CLIENT_TIMEOUT`, default 60 s), request
  bodies are capped at `METER_MAX_BODY_BYTES` (default 32 MiB), and concurrency
  is capped at `METER_MAX_CONCURRENT` (default 128).
- **Persistence:** Usage records are kept for `METER_KEEP_HOURS` (default 48 h)
  in memory and in `/var/lib/ollama-meter/usage.jsonl` (rotated at 8 MiB to
  `usage.jsonl.1`).
- **Availability:** The meter sits in the request path; if it restarts, systemd
  brings it back within one second.
- **Optional GPU telemetry:** Custom `/_meter/usage` implementations that also
  serve `{"v": 1, ...}` may include a `gpu` object (`busyPct`, optional
  `avgBusyPct`, `vramUsedGb`, `vramTotalGb`, `tempC`, `powerW`). When present,
  Burn Bar surfaces live remote GPU compute %, memory, temperature, and power on
  the shared box card and tracks total GPU memory in the card sparkline.

#!/usr/bin/env python3
"""ollama-meter: a transparent reverse proxy in front of Ollama that writes
one journal line per inference request with the token counts Ollama itself
never persists.

Ollama 0.15 keeps no per-request token record anywhere: nothing in the
journal (OLLAMA_DEBUG=1 only adds the prompt-cache slot line), no metrics
endpoint, and /api/ps knows nothing about traffic. Every response *does*
carry prompt_eval_count and eval_count, but only the client sees them. So
this sits on Ollama's public port, forwards everything byte for byte, and
reads those two numbers off the way out. Whatever asks (a bar widget on
another machine, a voice server, `ollama run`) is counted the same.

Python 3 standard library only. Streaming responses are relayed chunk by
chunk with read1(), so a token reaches the client as soon as Ollama emits
it; only the tail of the body is kept for metering.

Journal line (stdout, one per metered request):

  meter ts=1788649079782 path=/api/generate model=llama3.2:3b status=200 \
        prompt=33 eval=137 ms=41875 client=100.64.0.2

ts is the request's end in epoch ms; prompt is prompt_eval_count (tokens
actually evaluated: cache hits are not included, since Ollama does not report
them); eval is eval_count. A request that failed or was cut off logs -1 for
a count it never received.

Environment: METER_LISTEN (default 0.0.0.0:11434), METER_UPSTREAM (default
127.0.0.1:11435), METER_TRUSTED_PROXIES (comma-separated proxy IPs allowed to
supply forwarding headers; loopback 127.0.0.1 and ::1 are always trusted),
METER_MAX_BODY_BYTES (default 33554432), METER_MAX_CONCURRENT (default 128).

Usage endpoint: GET /_meter/usage?window=MINUTES&buckets=N answers from the
meter itself (never forwarded) with the tokens and requests of EVERY client that
went through it: totals, per model, per client and per time bucket, plus how many
requests are in flight. It exists because Ollama keeps no such counts, and a
shared box wants one number for all its callers, not each caller's own. Records
(never prompt or reply text) are kept in memory for METER_KEEP_HOURS (default 48)
and, when METER_USAGE_FILE is set, appended there as JSON lines and reloaded on
start, so a restart does not reset the picture. A client is named by peer
address; Tailscale-User-Login and X-Forwarded-For are honored only from trusted
proxies.
"""

import http.client
import http.server
import json
import os
import re
import socket
import socketserver
import sys
import threading
import time
import urllib.parse


def _env_int(name, default, minimum=1):
    raw = os.environ.get(name)
    if not raw:
        return default
    try:
        value = int(raw)
    except ValueError:
        return default
    return value if value >= minimum else default


def _parse_trusted_proxies(raw):
    trusted = {"127.0.0.1", "::1"}
    for item in (raw or "").split(","):
        item = item.strip()
        if item:
            trusted.add(item)
    return frozenset(trusted)


LISTEN = os.environ.get("METER_LISTEN") or "0.0.0.0:11434"
UPSTREAM = os.environ.get("METER_UPSTREAM") or "127.0.0.1:11435"
# Paths whose responses carry token counts. Everything else is forwarded
# and not logged.
METERED = ("/api/generate", "/api/chat", "/api/embed", "/api/embeddings",
           "/v1/chat/completions", "/v1/completions", "/v1/embeddings")
# The counts sit in the final JSON object of the body, which for a stream is
# the last NDJSON line (done:true) or the last SSE data: event. Keeping the
# tail is enough; a 300-word answer streams ~100 KB of text before it.
TAIL_BYTES = 64 * 1024
CHUNK = 64 * 1024
MAX_BODY_BYTES = _env_int("METER_MAX_BODY_BYTES", 32 * 1024 * 1024)
CLIENT_TIMEOUT = _env_int("METER_CLIENT_TIMEOUT", 60)
MAX_CONCURRENT = _env_int("METER_MAX_CONCURRENT", 128)
# Model load on a Jetson takes ~35 s and a long generation minutes; the
# upstream read timeout has to outlast a silent stretch between tokens, not
# the whole request.
UPSTREAM_TIMEOUT = 600
HOP_BY_HOP = frozenset({"connection", "keep-alive", "proxy-authenticate", "proxy-authorization",
                        "te", "trailers", "transfer-encoding", "upgrade", "host"})
REQUEST_STRIP_HEADERS = HOP_BY_HOP | {"content-length"}
RESPONSE_STRIP_HEADERS = HOP_BY_HOP | {"content-length", "date", "server"}
TRUSTED_PROXIES = _parse_trusted_proxies(os.environ.get("METER_TRUSTED_PROXIES", ""))

_log_lock = threading.Lock()
_file_lock = threading.Lock()
_concurrency = threading.BoundedSemaphore(MAX_CONCURRENT)

KEEP_MS = int(float(os.environ.get("METER_KEEP_HOURS") or "48") * 3600_000)
USAGE_FILE = os.environ.get("METER_USAGE_FILE", "")
USAGE_ROTATE_BYTES = 8 * 1024 * 1024
USAGE_PATH = "/_meter/usage"
_records = []               # (ts, model, client, status, prompt, eval, ms), oldest first
_records_lock = threading.Lock()
_inflight = 0

_RE_PROMPT_EVAL = re.compile(r'"prompt_eval_count"\s*:\s*(\d{1,12})(?=\s*[,}])')
_RE_EVAL_COUNT = re.compile(r'"eval_count"\s*:\s*(\d{1,12})(?=\s*[,}])')
_RE_PROMPT_TOKENS = re.compile(r'"prompt_tokens"\s*:\s*(\d{1,12})(?=\s*[,}])')
_RE_COMPLETION_TOKENS = re.compile(r'"completion_tokens"\s*:\s*(\d{1,12})(?=\s*[,}])')
_RE_DONE_REASON = re.compile(r'"done_reason"\s*:\s*"([A-Za-z0-9_-]{1,32})"(?=\s*[,}])')
_RE_MODEL = re.compile(r'"model"\s*:\s*"([^"\\\x00-\x1f]{1,128})"(?=\s*[,}])')


class RequestError(Exception):
    def __init__(self, status, message):
        super().__init__(message)
        self.status = status
        self.message = message


def log(line):
    with _log_lock:
        sys.stdout.write(line + "\n")
        sys.stdout.flush()


def is_ipv6_literal(host):
    addr = str(host or "").split("%", 1)[0]
    try:
        socket.inet_pton(socket.AF_INET6, addr)
        return True
    except OSError:
        return False


def split_hostport(text, default_port):
    text = str(text or "").strip()
    if not text:
        return "0.0.0.0", default_port
    if text.startswith("["):
        end = text.find("]")
        if end < 0:
            raise ValueError("unclosed IPv6 bracket in %r" % (text,))
        host = text[1:end]
        rest = text[end + 1:]
        if not rest:
            return host, default_port
        if not rest.startswith(":"):
            raise ValueError("unexpected trailing characters in %r" % (text,))
        return host, int(rest[1:])
    if text.count(":") > 1:
        return text, default_port
    if ":" in text:
        host, _, port = text.rpartition(":")
        return host or "0.0.0.0", int(port)
    return text, default_port


def _peer_ip(addr):
    text = str(addr or "").strip()
    if text.lower().startswith("::ffff:"):
        return text[7:]
    return text


def count_of(obj, *keys):
    for key in keys:
        value = obj.get(key) if isinstance(obj, dict) else None
        if isinstance(value, bool):
            continue
        if isinstance(value, int) and 0 <= value < 10**12:
            return value
    return -1


def _last_regex_int(pattern, text):
    last = None
    for match in pattern.finditer(text):
        last = match
    if last is None:
        return -1
    value = int(last.group(1))
    return value if 0 <= value < 10**12 else -1


def _last_regex_str(pattern, text):
    last = None
    for match in pattern.finditer(text):
        last = match
    return last.group(1) if last is not None else ""


def parse_tail(tail):
    """(prompt, eval, model, done_reason, has_error) from the tail of a response
    body. Tries full JSON parsing on candidate objects first; if every candidate
    fails JSON parsing (for example a >64 KiB non-streamed /api/embed or
    /api/generate body whose opening brace was truncated), falls back to bounded
    regex extraction on the tail."""
    text = tail.decode("utf-8", "replace")
    candidates = []
    stripped = text.strip()
    if stripped.endswith("}"):
        # Non-streamed: the whole document (or as much of it as the tail holds).
        candidates.append(stripped[stripped.rfind("\n{") + 1:] if "\n{" in stripped else stripped)
    for line in reversed(stripped.splitlines()):
        line = line.strip()
        if line.startswith("data:"):
            line = line[5:].strip()
        if line.startswith("{"):
            candidates.append(line)
            if len(candidates) > 4:
                break
    parsed_any = False
    fallback_model = ""
    fallback_reason = ""
    has_error = False
    for raw in candidates:
        try:
            obj = json.loads(raw)
        except ValueError:
            continue
        if not isinstance(obj, dict):
            continue
        parsed_any = True
        if obj.get("error"):
            has_error = True
        usage = obj.get("usage") if isinstance(obj.get("usage"), dict) else {}
        prompt = count_of(obj, "prompt_eval_count")
        if prompt < 0:
            prompt = count_of(usage, "prompt_tokens")
        evaluated = count_of(obj, "eval_count")
        if evaluated < 0:
            evaluated = count_of(usage, "completion_tokens")
        model = obj.get("model") if isinstance(obj.get("model"), str) else ""
        reason = obj.get("done_reason") if isinstance(obj.get("done_reason"), str) else ""
        if not fallback_model and model:
            fallback_model = model
        if not fallback_reason and reason:
            fallback_reason = reason
        if prompt >= 0 or evaluated >= 0:
            return prompt, evaluated, model, reason, has_error
    if parsed_any:
        return -1, -1, fallback_model, fallback_reason, has_error
    # All JSON candidates failed (likely >TAIL_BYTES final JSON object): bounded regex fallback.
    window = text[-TAIL_BYTES:]
    prompt = _last_regex_int(_RE_PROMPT_EVAL, window)
    if prompt < 0:
        prompt = _last_regex_int(_RE_PROMPT_TOKENS, window)
    evaluated = _last_regex_int(_RE_EVAL_COUNT, window)
    if evaluated < 0:
        evaluated = _last_regex_int(_RE_COMPLETION_TOKENS, window)
    reason = _last_regex_str(_RE_DONE_REASON, window)
    model = _last_regex_str(_RE_MODEL, window)
    return prompt, evaluated, model, reason, False


def counts_from_tail(tail):
    """(prompt, eval, model) from the last JSON object in a response body:
    a plain JSON document, the last line of an NDJSON stream, or the last
    non-[DONE] SSE data: event. Any of them may carry Ollama's
    prompt_eval_count/eval_count or OpenAI's usage.{prompt,completion}_tokens."""
    prompt, evaluated, model, _reason, _has_error = parse_tail(tail)
    if prompt < 0 and evaluated < 0:
        return -1, -1, ""
    return prompt, evaluated, model


def is_empty_keepalive(req):
    """True for Ollama warm/evict calls carrying keep_alive with no prompt/input/messages."""
    if not isinstance(req, dict) or "keep_alive" not in req:
        return False
    prompt = req.get("prompt")
    messages = req.get("messages")
    inp = req.get("input")
    has_prompt = isinstance(prompt, str) and bool(prompt)
    has_messages = isinstance(messages, list) and len(messages) > 0
    has_input = (isinstance(inp, str) and bool(inp)) or (isinstance(inp, list) and len(inp) > 0)
    return not (has_prompt or has_messages or has_input)


def _valid_record(r):
    if not isinstance(r, list) or len(r) != 7:
        return False
    for idx in (0, 3, 4, 5, 6):
        if isinstance(r[idx], bool) or not isinstance(r[idx], int):
            return False
    for idx in (1, 2):
        if not isinstance(r[idx], str):
            return False
    return True


def record_usage(rec, persist=True):
    """Keep one request for the usage endpoint, and append it to the file when asked."""
    with _records_lock:
        _records.append(rec)
        floor = rec[0] - KEEP_MS
        if len(_records) > 50_000 or _records[0][0] < floor:
            while _records and (_records[0][0] < floor or len(_records) > 200_000):
                _records.pop(0)
    if persist and USAGE_FILE:
        with _file_lock:
            try:
                if os.path.exists(USAGE_FILE) and os.path.getsize(USAGE_FILE) > USAGE_ROTATE_BYTES:
                    os.replace(USAGE_FILE, USAGE_FILE + ".1")
                with open(USAGE_FILE, "a", encoding="utf-8") as fh:
                    fh.write(json.dumps(list(rec)) + "\n")
            except OSError:
                pass


def load_usage():
    if not USAGE_FILE:
        return
    with _file_lock:
        for path in (USAGE_FILE + ".1", USAGE_FILE):
            if not os.path.exists(path):
                continue
            try:
                with open(path, encoding="utf-8", errors="replace") as fh:
                    for line in fh:
                        try:
                            r = json.loads(line)
                        except ValueError:
                            continue
                        if _valid_record(r):
                            record_usage(tuple(r), persist=False)
            except OSError:
                pass


def usage_summary(window_min, buckets, now_ms=None):
    """Aggregate the kept records over the last window_min minutes. Tokens count only
    requests that returned 200 with at least one count; anything else is an error."""
    now_ms = int(time.time() * 1000) if now_ms is None else now_ms
    window_min = max(1, min(int(window_min), KEEP_MS // 60_000))
    buckets = max(1, min(int(buckets), 240))
    since = now_ms - window_min * 60_000
    width = (window_min * 60_000) / buckets
    total = {"requests": 0, "errors": 0, "prompt": 0, "output": 0, "ms": 0}
    by_model, by_client = {}, {}
    series = [{"t": int(since + i * width), "requests": 0, "tokens": 0} for i in range(buckets)]
    last = 0
    speed = [0, 0]
    with _records_lock:
        rows = [r for r in _records if r[0] >= since]
    for ts, model, client, status, prompt, evaluated, ms in rows:
        ok = status == 200 and (prompt >= 0 or evaluated >= 0)      # an embedding has no output count
        prompt, evaluated = max(prompt, 0), max(evaluated, 0)
        total["requests"] += 1
        last = max(last, ts)
        slot = series[min(buckets - 1, int((ts - since) / width))]
        slot["requests"] += 1
        if not ok:
            total["errors"] += 1
            continue
        tokens = prompt + evaluated
        total["prompt"] += prompt
        total["output"] += evaluated
        total["ms"] += ms
        slot["tokens"] += tokens
        if evaluated > 0 and ms > 0:
            speed[0] += evaluated
            speed[1] += ms
        for table, key in ((by_model, model), (by_client, client)):
            row = table.setdefault(key or "-", {"requests": 0, "tokens": 0})
            row["requests"] += 1
            row["tokens"] += tokens

    def top(table, n=12):
        return dict(sorted(table.items(), key=lambda kv: -kv[1]["tokens"])[:n])
    return {"v": 1, "now": now_ms, "windowMin": window_min, "since": since, "lastAt": last,
            "inflight": _inflight, "total": total,
            "tokPerSec": round(speed[0] * 1000 / speed[1], 1) if speed[1] else 0,
            "byModel": top(by_model), "byClient": top(by_client), "buckets": series}


def safe_token(text, limit=96):
    """One word for the journal line: no spaces, no control characters."""
    out = "".join(c if c.isprintable() and not c.isspace() else "_" for c in str(text or ""))
    return out[:limit] or "-"


class Proxy(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "ollama-meter/1.0"

    def setup(self):
        super().setup()
        try:
            self.connection.settimeout(CLIENT_TIMEOUT)
        except OSError:
            pass

    def log_message(self, fmt, *args):  # quiet: the meter line is the log
        pass

    def read_body(self):
        te_headers = self.headers.get_all("Transfer-Encoding") or []
        cl_headers = self.headers.get_all("Content-Length") or []
        # RFC 9112 section 6.3: reject messages carrying both Transfer-Encoding and Content-Length.
        if te_headers and cl_headers:
            raise RequestError(400, "conflicting Transfer-Encoding and Content-Length headers")
        if te_headers:
            encodings = [tok.strip().lower() for hdr in te_headers for tok in hdr.split(",") if tok.strip()]
            if encodings != ["chunked"]:
                raise RequestError(400, "unsupported Transfer-Encoding")
            parts = []
            total = 0
            while True:
                raw_line = self.rfile.readline(8192)
                if not raw_line or not raw_line.endswith(b"\n"):
                    raise RequestError(400, "malformed chunk size line")
                size_token = raw_line.split(b";", 1)[0].strip()
                if (not size_token or len(size_token) > 16
                        or not all(c in b"0123456789abcdefABCDEF" for c in size_token)):
                    raise RequestError(400, "invalid chunk size")
                size = int(size_token, 16)
                if size == 0:
                    trailers = 0
                    while True:
                        line = self.rfile.readline(8192)
                        if line in (b"\r\n", b"\n"):
                            break
                        if not line or not line.endswith(b"\n"):
                            raise RequestError(400, "truncated chunked body")
                        trailers += 1
                        if trailers > 64:
                            raise RequestError(400, "too many chunk trailers")
                    return b"".join(parts)
                if total + size > MAX_BODY_BYTES:
                    raise RequestError(413, "request body too large")
                remaining = size
                while remaining > 0:
                    chunk = self.rfile.read(min(remaining, CHUNK))
                    if not chunk:
                        raise RequestError(400, "truncated chunked body")
                    parts.append(chunk)
                    remaining -= len(chunk)
                    total += len(chunk)
                crlf = self.rfile.readline(8192)
                if crlf not in (b"\r\n", b"\n"):
                    raise RequestError(400, "malformed chunk terminator")
        if cl_headers:
            parsed = []
            for hdr in cl_headers:
                for token in hdr.split(","):
                    token = token.strip()
                    if not token or not (token.isascii() and token.isdigit()):
                        raise RequestError(400, "invalid Content-Length header")
                    parsed.append(int(token))
            if len(set(parsed)) != 1:
                raise RequestError(400, "conflicting Content-Length headers")
            expected = parsed[0]
            if expected > MAX_BODY_BYTES:
                raise RequestError(413, "request body too large")
            parts = []
            remaining = expected
            while remaining > 0:
                chunk = self.rfile.read(min(remaining, CHUNK))
                if not chunk:
                    raise RequestError(400, "truncated request body")
                parts.append(chunk)
                remaining -= len(chunk)
            return b"".join(parts)
        return b""

    def serve_usage(self):
        query = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)

        def number(name, default):
            try:
                return int(float(query.get(name, [default])[0]))
            except (ValueError, OverflowError):
                return default
        payload = json.dumps(usage_summary(number("window", 1440), number("buckets", 24))).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("Connection", "close")
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(payload)
        self.close_connection = True

    def client_name(self):
        peer = self.client_address[0]
        if peer in TRUSTED_PROXIES or _peer_ip(peer) in TRUSTED_PROXIES:
            for header in ("Tailscale-User-Login", "X-Forwarded-For"):
                value = (self.headers.get(header) or "").split(",")[0].strip()
                if value:
                    return safe_token(value, 64)
        return safe_token(peer, 64)

    def relay(self):
        global _inflight
        if not _concurrency.acquire(blocking=False):
            self.send_error_json(503, "ollama-meter: too many concurrent requests")
            return
        try:
            if self.command in ("GET", "HEAD") and self.path.split("?", 1)[0] == USAGE_PATH:
                return self.serve_usage()
            started = time.monotonic()
            try:
                body = self.read_body()
            except RequestError as e:
                self.send_error_json(e.status, "ollama-meter: %s" % e.message)
                return
            except (socket.timeout, TimeoutError):
                self.send_error_json(408, "ollama-meter: request timed out")
                return
            except OSError:
                self.close_connection = True
                return
            metered = self.command == "POST" and self.path.split("?", 1)[0] in METERED
            if metered:
                with _records_lock:
                    _inflight += 1
            try:
                self.relay_metered(started, body, metered)
            finally:
                if metered:
                    with _records_lock:
                        _inflight -= 1
        finally:
            _concurrency.release()

    def relay_metered(self, started, body, metered):
        model = ""
        empty_keepalive = False
        if metered:
            try:
                req = json.loads(body.decode("utf-8"))
                if isinstance(req, dict):
                    if isinstance(req.get("model"), str):
                        model = req["model"]
                    empty_keepalive = is_empty_keepalive(req)
            except ValueError:
                pass

        headers = {k: v for k, v in self.headers.items() if k.lower() not in REQUEST_STRIP_HEADERS}
        headers["Content-Length"] = str(len(body))
        host, port = split_hostport(UPSTREAM, 11435)
        headers["Host"] = ("[%s]:%d" % (host, port)) if ":" in host else ("%s:%d" % (host, port))
        status = 502
        tail = b""
        conn = None
        try:
            try:
                conn = http.client.HTTPConnection(host, port, timeout=UPSTREAM_TIMEOUT)
                conn.request(self.command, self.path, body=body, headers=headers)
                resp = conn.getresponse()
            except (OSError, http.client.HTTPException) as e:
                self.send_error_json(502, "ollama-meter: upstream unavailable: %s" % e)
                if metered:
                    self.meter(model, 502, -1, -1, started)
                return

            status = resp.status
            no_body = self.command == "HEAD" or status in (204, 304) or 100 <= status < 200
            try:
                self.send_response(status)
                length = resp.getheader("Content-Length")
                for key, value in resp.getheaders():
                    if key.lower() in RESPONSE_STRIP_HEADERS:
                        continue
                    self.send_header(key, value)
                chunked = (not no_body) and (length is None)
                if chunked:
                    self.send_header("Transfer-Encoding", "chunked")
                elif length is not None and not (status in (204, 304) or 100 <= status < 200):
                    self.send_header("Content-Length", length)
                self.send_header("Connection", "close")
                self.end_headers()
                if not no_body:
                    while True:
                        data = resp.read1(CHUNK)
                        if not data:
                            break
                        if chunked:
                            self.wfile.write(b"%x\r\n%s\r\n" % (len(data), data))
                        else:
                            self.wfile.write(data)
                        self.wfile.flush()
                        tail = (tail + data)[-TAIL_BYTES:]
                    if chunked:
                        self.wfile.write(b"0\r\n\r\n")
                        self.wfile.flush()
            except (BrokenPipeError, ConnectionResetError, socket.timeout, TimeoutError,
                    OSError, http.client.HTTPException):
                # The client went away or upstream dropped/stalled mid-stream.
                # Closing the upstream connection tells Ollama to stop generating.
                pass
        finally:
            if conn is not None:
                try:
                    conn.close()
                except OSError:
                    pass
        self.close_connection = True
        if metered:
            prompt, evaluated, resp_model, done_reason, has_error = parse_tail(tail)
            if (status == 200 and prompt < 0 and evaluated < 0 and not has_error
                    and (done_reason in ("load", "unload") or empty_keepalive)):
                prompt, evaluated = 0, 0
            self.meter(model or resp_model, status, prompt, evaluated, started)

    def meter(self, model, status, prompt, evaluated, started):
        now = int(time.time() * 1000)
        elapsed = int((time.monotonic() - started) * 1000)
        record_usage((now, safe_token(model, 64), self.client_name(), status, prompt, evaluated, elapsed))
        log("meter ts=%d path=%s model=%s status=%d prompt=%d eval=%d ms=%d client=%s" % (
            now, safe_token(self.path.split("?", 1)[0]), safe_token(model),
            status, prompt, evaluated, elapsed,
            safe_token(self.client_address[0], 64)))

    def send_error_json(self, code, message):
        payload = json.dumps({"error": message}).encode()
        try:
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(payload)))
            self.send_header("Connection", "close")
            self.end_headers()
            if self.command != "HEAD":
                self.wfile.write(payload)
        except OSError:
            pass
        self.close_connection = True

    do_GET = do_POST = do_PUT = do_DELETE = do_HEAD = do_OPTIONS = do_PATCH = relay


class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True
    request_queue_size = 64

    def __init__(self, server_address, RequestHandlerClass, bind_and_activate=True):
        self.address_family = socket.AF_INET6 if is_ipv6_literal(server_address[0]) else socket.AF_INET
        super().__init__(server_address, RequestHandlerClass, bind_and_activate=bind_and_activate)


def main():
    host, port = split_hostport(LISTEN, 11434)
    Server.address_family = socket.AF_INET6 if is_ipv6_literal(host) else socket.AF_INET
    load_usage()
    server = Server((host, port), Proxy)
    listen_disp = ("[%s]:%d" % (host, port)) if ":" in host else ("%s:%d" % (host, port))
    log("ollama-meter listening on %s, upstream %s" % (listen_disp, UPSTREAM))
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

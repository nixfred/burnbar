"""Regression suite for collector audit fixes (COL-1 through COL-14)."""
import ast
import datetime
import fcntl
import http.client
import io
import json
import math
import os
import stat
import subprocess
import sys
import tempfile
import threading
import types
import unittest
import urllib.error
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
COLLECT = REPO / "bin" / "burnbar-collect"
SRC = COLLECT.read_text()

SEC = 1000
MIN = 60 * SEC
HOUR = 3600 * SEC
DAY = 24 * HOUR
NOW_MS = 1_795_862_000_000


def iso(ms):
    return datetime.datetime.fromtimestamp(ms / 1000, datetime.timezone.utc).isoformat()


def load_funcs(want_fn, want_const=(), extra=None):
    """Extract selected functions and constants from bin/burnbar-collect."""
    tree = ast.parse(SRC)
    want_fn = set(want_fn)
    want_const = set(want_const)
    body = [
        n for n in tree.body
        if isinstance(n, (ast.Import, ast.ImportFrom))
        or (isinstance(n, ast.FunctionDef) and n.name in want_fn)
        or (isinstance(n, ast.Assign) and getattr(n.targets[0], "id", "") in want_const)
    ]
    ns = {}
    exec(compile(ast.Module(body=body, type_ignores=[]), "<audit>", "exec"), ns)
    if extra:
        ns.update(extra)
    return ns


def make_env(root, now_ms=NOW_MS, extra=None):
    home = root / "home"
    state = root / "state"
    cache = root / "cache"
    home.mkdir(parents=True, exist_ok=True)
    state.mkdir(parents=True, exist_ok=True)
    cache.mkdir(parents=True, exist_ok=True)
    env = dict(
        os.environ,
        HOME=str(home),
        GROK_HOME=str(home / ".grok"),
        AGY_DIR=str(home / ".gemini" / "antigravity-cli"),
        XDG_STATE_HOME=str(state),
        XDG_CACHE_HOME=str(cache),
        XDG_DATA_HOME=str(home / ".local" / "share"),
        BURNBAR_NOW_MS=str(now_ms),
        NO_PROXY="127.0.0.1",
        no_proxy="127.0.0.1",
    )
    for k in (
        "KIMI_API_KEY", "KIMI_BASE_URL", "OPENCODE_GO_API_KEY", "BURNBAR_METER_JOURNAL",
        "BURNBAR_LOCAL_LEDGER", "BURNBAR_HEX_URL", "BURNBAR_NO_LOCAL",
        "BURNBAR_LOCAL_HOST", "BURNBAR_METER_UNIT", "BURNBAR_OLLAMA_UNIT",
        "http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY",
    ):
        env.pop(k, None)
    if extra:
        env.update(extra)
    return home, state, env


class _StubHTTPHandler(BaseHTTPRequestHandler):
    hits = []
    routes = {}

    def do_GET(self):
        self.__class__.hits.append(self.path)
        body = self.__class__.routes.get(self.path)
        if body is None:
            self.send_response(404)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        raw = json.dumps(body).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def log_message(self, *_args):
        pass


class TestCol01Locking(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)

    def test_help_creates_zero_files_in_state_dir(self):
        _home, state, env = make_env(self.root)
        run = subprocess.run(
            [sys.executable, str(COLLECT), "--help"],
            env=env, capture_output=True, text=True, check=True, timeout=15,
        )
        self.assertIn("--window", run.stdout)
        self.assertEqual(list(state.rglob("*")), [])

    def test_unwritable_out_dir_prints_single_clean_line_no_traceback(self):
        _home, state, env = make_env(self.root)
        state.chmod(0o500)
        self.addCleanup(lambda: state.chmod(0o700))
        run = subprocess.run(
            [sys.executable, str(COLLECT), "--no-local"],
            env=env, capture_output=True, text=True, timeout=15,
        )
        self.assertNotEqual(run.returncode, 0)
        self.assertTrue(run.stderr.startswith("burnbar-collect: cannot"), run.stderr)
        self.assertNotIn("Traceback", run.stderr)

    def test_held_lock_exits_zero_before_scans_probes_or_clobbering(self):
        home, state, env = make_env(self.root)
        out_dir = state / "omarchy" / "burnbar"
        out_dir.mkdir(parents=True)
        history = out_dir / "history.json"
        history.write_text('{"sentinel": true}')
        lock_path = out_dir / "collect.lock"
        lock_path.write_text("held\n")

        # Seed a Claude transcript that must not be scanned while locked.
        proj = home / ".claude" / "projects" / "p"
        proj.mkdir(parents=True)
        (proj / "s.jsonl").write_text(json.dumps({
            "timestamp": iso(NOW_MS - 10_000),
            "message": {"id": "m1", "model": "claude-test", "usage": {"output_tokens": 500}},
        }) + "\n")

        _StubHTTPHandler.hits = []
        _StubHTTPHandler.routes = {
            "/api/ps": {"models": []},
            "/me": {"user_level_name": "Pro", "email": "u@example.com"},
            "/usages": {"limits": []},
        }
        server = HTTPServer(("127.0.0.1", 0), _StubHTTPHandler)
        url = "http://127.0.0.1:%d" % server.server_address[1]
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(lambda: (server.shutdown(), server.server_close()))

        env["KIMI_API_KEY"] = "test-key"
        env["KIMI_BASE_URL"] = url

        with open(lock_path, "r+") as holder:
            fcntl.flock(holder, fcntl.LOCK_EX | fcntl.LOCK_NB)
            try:
                run = subprocess.run(
                    [sys.executable, str(COLLECT), "--no-local", "--hex-url", url],
                    env=env, capture_output=True, text=True, timeout=15,
                )
            finally:
                fcntl.flock(holder, fcntl.LOCK_UN)

        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertEqual(_StubHTTPHandler.hits, [], "locked collector must not hit HTTP probes")
        self.assertEqual(history.read_text(), '{"sentinel": true}')
        self.assertFalse((out_dir / "scan-cache.json").exists())
        self.assertEqual(lock_path.read_text(), "held\n", "append mode must not truncate lock file")


class TestCol02ZeroTimeAndDateGuards(unittest.TestCase):
    def setUp(self):
        self.ns = load_funcs(
            ["parse_iso_ms", "window_ms_for", "window_id", "pace_for",
             "gift_reset_at", "burndown_series", "recent_rate_per_hour", "local_midnight_ms"],
            ["GIFT_MIN_DROP", "GIFT_ID_SLACK_MS", "SERIES_MAX_POINTS",
             "RATE_WINDOW_MS", "RATE_WINDOW_SHARE", "RATE_MIN_SPAN_MS", "DAILY_MIN_WINDOW_MS"],
            {"now_ms": NOW_MS, "PACE": {"samples": {}, "next": []}},
        )

    def test_parse_iso_ms_rejects_go_zero_time_and_pre_epoch(self):
        fn = self.ns["parse_iso_ms"]
        for raw in (
            "0001-01-01T00:00:00Z",
            "0001-01-01T00:00:00.000000000Z",
            "1969-12-31T23:59:59Z",
            "1970-01-01T00:00:00Z",
            "not-a-timestamp",
            "",
            None,
        ):
            self.assertEqual(fn(raw), 0, repr(raw))
        self.assertGreater(fn("2026-11-03T02:48:48.377264528Z"), 1_700_000_000_000)

    def test_window_ms_for_guards_nonpositive_bool_and_overflow(self):
        fn = self.ns["window_ms_for"]
        for bad in (0, -62135596800000, True, False, 10**25):
            self.assertEqual(fn("Monthly (total)", bad, 0), 30 * DAY, repr(bad))

    def test_pace_for_checks_left_ms_before_window_ms_for(self):
        calls = []
        orig = self.ns["window_ms_for"]

        def spy(*args):
            calls.append(args)
            return orig(*args)

        self.ns["window_ms_for"] = spy
        past = iso(NOW_MS - HOUR)
        p = self.ns["pace_for"]({"label": "Monthly (total)", "percent": 0.4, "resetsAt": past}, "k", True)
        self.assertEqual(p["windowMs"], 0)
        self.assertEqual(calls, [], "window_ms_for must not be called for expired windows")

        zero_p = self.ns["pace_for"](
            {"label": "Monthly (total)", "percent": 0.4, "resetsAt": "0001-01-01T00:00:00Z"}, "k", True)
        self.assertEqual(zero_p["windowMs"], 0)
        self.assertEqual(calls, [])

    def test_fetch_hex_ps_go_zero_time_becomes_zero_expires_at(self):
        _StubHTTPHandler.hits = []
        _StubHTTPHandler.routes = {
            "/api/ps": {"models": [{
                "name": "llama3:8b", "size_vram": 5_000_000_000,
                "context_length": 8192, "expires_at": "0001-01-01T00:00:00Z",
            }]},
            "/api/tags": {"models": []},
            "/api/version": {"version": "0.9.0"},
        }
        server = HTTPServer(("127.0.0.1", 0), _StubHTTPHandler)
        url = "http://127.0.0.1:%d" % server.server_address[1]
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(lambda: (server.shutdown(), server.server_close()))

        with tempfile.TemporaryDirectory() as tmp:
            _home, _state, env = make_env(Path(tmp))
            run = subprocess.run(
                [sys.executable, str(COLLECT), "--no-local", "--hex-url", url, "--print"],
                env=env, capture_output=True, text=True, check=True, timeout=20,
            )
            data = json.loads(run.stdout)
        self.assertEqual(data["hex"]["box"]["loaded"][0]["expiresAt"], 0)


class TestCol03KimiAndPaceHardening(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.out = Path(self.tmp.name)

    def _kimi_ns(self, opener):
        ns = load_funcs(
            ["kimi_window_label", "kimi_limits_from_usages", "kimi_recently_tried",
             "kimi_note_try", "refresh_kimi_usage", "refresh_kimi_plan",
             "write_atomic", "clean_account"],
            ["KIMI_USAGE_TTL_MS", "KIMI_PLAN_TTL_MS", "KIMI_RETRY_MS",
             "MALFORMED", "ACCOUNT_MAX"],
            {"now_ms": NOW_MS, "OUT_DIR": self.out, "kimi_api_key": lambda: "test-key"},
        )
        ns["urllib"] = types.SimpleNamespace(
            request=types.SimpleNamespace(
                Request=lambda url, headers=None: types.SimpleNamespace(full_url=url, headers=headers or {}),
                urlopen=opener,
            ),
            error=urllib.error,
        )
        return ns

    def test_refresh_kimi_catches_http_exception_and_malformed(self):
        for exc in (
            http.client.RemoteDisconnected("closed"),
            http.client.IncompleteRead(b"partial"),
            OverflowError("huge"),
            KeyError("missing"),
        ):
            def boom(_req, timeout=0, e=exc):
                raise e

            ns = self._kimi_ns(boom)
            (self.out / "kimi-usage.tried").unlink(missing_ok=True)
            (self.out / "kimi-plan.tried").unlink(missing_ok=True)
            ns["refresh_kimi_usage"]()
            ns["refresh_kimi_plan"]()

    def test_refresh_kimi_survives_non_dict_cached_files(self):
        calls = []

        def ok(req, timeout=0):
            calls.append(req.full_url)
            if req.full_url.endswith("/me"):
                return io.BytesIO(json.dumps({"user_level_name": "Pro", "email": "a@example.com"}).encode())
            return io.BytesIO(json.dumps({
                "usages": {"limit_month_total": {"used_ratio": 0.2, "reset_time": "2099-01-01T00:00:00Z"}},
            }).encode())

        for bad in ("[1, 2, 3]", "null", "42", '"str"'):
            (self.out / "kimi-usage.json").write_text(bad)
            (self.out / "kimi-plan.json").write_text(bad)
            (self.out / "kimi-usage.tried").unlink(missing_ok=True)
            (self.out / "kimi-plan.tried").unlink(missing_ok=True)
            calls.clear()
            ns = self._kimi_ns(ok)
            ns["refresh_kimi_usage"]()
            ns["refresh_kimi_plan"]()
            self.assertEqual(len(calls), 2, bad)
            self.assertIsInstance(json.loads((self.out / "kimi-usage.json").read_text()), dict)
            self.assertIsInstance(json.loads((self.out / "kimi-plan.json").read_text()), dict)

    def test_kimi_limits_from_usages_rejects_bad_types_bool_nan_inf_and_bounds(self):
        ns = load_funcs(["kimi_window_label", "kimi_limits_from_usages"])
        parse = ns["kimi_limits_from_usages"]
        label = ns["kimi_window_label"]

        self.assertEqual(label({"duration": True, "timeUnit": "TIME_UNIT_MINUTE"}), "")
        self.assertEqual(label({"duration": float("inf"), "timeUnit": "TIME_UNIT_MINUTE"}), "")
        self.assertEqual(parse({"limits": 123, "usages": ["bad"]}), [])
        self.assertEqual(parse("not-a-dict"), [])

        rows = parse({
            "limits": [
                {"window": {"duration": 300, "timeUnit": "TIME_UNIT_MINUTE"},
                 "detail": {"limit": True, "used": 1}},
                {"window": {"duration": 300, "timeUnit": "TIME_UNIT_MINUTE"},
                 "detail": {"limit": 100, "used": True}},
                {"window": {"duration": 300, "timeUnit": "TIME_UNIT_MINUTE"},
                 "detail": {"limit": 100, "used": "NaN"}},
                {"window": {"duration": 300, "timeUnit": "TIME_UNIT_MINUTE"},
                 "detail": {"limit": 1e-308, "used": 1e308}},
                {"window": {"duration": 60, "timeUnit": "TIME_UNIT_" + "x" * 200},
                 "detail": {"limit": "10", "used": "3", "resetTime": "2099-01-01T00:00:00Z" + "z" * 100}},
            ],
            "usages": {
                "limit_5h": {"used_ratio": float("nan")},
                "limit_month_total": {"used_ratio": "NaN"},
                "limit_month_code": {"used_ratio": True},
            },
        })
        self.assertEqual(len(rows), 1)
        self.assertAlmostEqual(rows[0]["percent"], 0.3)
        self.assertLessEqual(len(rows[0]["label"]), 64)
        self.assertLessEqual(len(rows[0]["resetsAt"]), 40)

    def test_with_kimi_plan_sanitizes_cached_rows_and_pace_rejects_bool_nan(self):
        home, state, env = make_env(self.out)
        burnbar_dir = state / "omarchy" / "burnbar"
        burnbar_dir.mkdir(parents=True)
        # Write raw JSON containing NaN, bool, non-dict entries, and oversized strings.
        raw_text = (
            '{"measuredAt": ' + str(NOW_MS - 1000) + ', "limits": ['
            '"junk", 42, '
            '{"label": "' + "L" * 100 + '", "percent": NaN, "resetsAt": "' + "R" * 100 + '"}, '
            '{"label": "bool-row", "percent": true, "resetsAt": "2099-01-01T00:00:00Z"}, '
            '{"label": "Weekly (7-day)", "percent": 0.25, "resetsAt": "2099-01-01T00:00:00Z"}'
            ']}'
        )
        (burnbar_dir / "kimi-usage.json").write_text(raw_text)
        run = subprocess.run(
            [sys.executable, str(COLLECT), "--no-local", "--print"],
            env=env, capture_output=True, text=True, check=True, timeout=20,
        )
        data = json.loads(run.stdout)
        lims = data["kimi"]["limits"]
        self.assertEqual(len(lims), 3)
        self.assertEqual(len(lims[0]["label"]), 64)
        self.assertEqual(len(lims[0]["resetsAt"]), 40)
        self.assertEqual(lims[0]["percent"], -1.0)
        self.assertEqual(lims[1]["percent"], -1.0)
        self.assertAlmostEqual(lims[2]["percent"], 0.25)

        ns = load_funcs(
            ["parse_iso_ms", "window_ms_for", "window_id", "pace_for",
             "gift_reset_at", "burndown_series", "recent_rate_per_hour", "local_midnight_ms"],
            ["GIFT_MIN_DROP", "GIFT_ID_SLACK_MS", "SERIES_MAX_POINTS",
             "RATE_WINDOW_MS", "RATE_WINDOW_SHARE", "RATE_MIN_SPAN_MS", "DAILY_MIN_WINDOW_MS"],
            {"now_ms": NOW_MS, "PACE": {"samples": {}, "next": []}},
        )
        future = iso(NOW_MS + 3 * DAY)
        for bad_pct in (True, False, float("nan"), float("inf"), float("-inf")):
            p = ns["pace_for"]({"label": "Weekly (7-day)", "percent": bad_pct, "resetsAt": future}, "k", True)
            self.assertEqual(p["windowMs"], 0, repr(bad_pct))
            self.assertEqual(p["ratio"], -1, repr(bad_pct))


class TestCol04And05And12LocalJournal(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)

    def _meter_line(self, ts_ms, prompt, generated, model="llama3.2:3b"):
        sec = ts_ms / 1000.0
        return (
            "%.6f host python3[100]: meter ts=%d path=/api/generate model=%s "
            "status=200 prompt=%d eval=%d ms=100 client=127.0.0.1"
        ) % (sec, ts_ms, model, prompt, generated)

    def test_col04_meter_journal_override_never_doubles_across_runs(self):
        _home, _state, env = make_env(self.root)
        j = self.root / "journal.txt"
        j.write_text("\n".join([
            self._meter_line(NOW_MS - 60_000, 30, 50),
            self._meter_line(NOW_MS - 30_000, 20, 24),
        ]) + "\n")
        env["BURNBAR_METER_JOURNAL"] = str(j)
        for run_idx in range(3):
            run = subprocess.run(
                [sys.executable, str(COLLECT), "--window", "360", "--print"],
                env=env, capture_output=True, text=True, check=True, timeout=20,
            )
            data = json.loads(run.stdout)
            self.assertEqual(data["local"]["total"], 124, f"run {run_idx + 1} doubled tokens")
            self.assertEqual(data["local"]["turns"], 2, f"run {run_idx + 1} doubled turns")

    def test_col04_cursorless_journalctl_never_doubles_across_runs(self):
        fake_bin = self.root / "bin"
        fake_bin.mkdir()
        line = self._meter_line(NOW_MS - 60_000, 40, 60)
        jc = fake_bin / "journalctl"
        jc.write_text("#!/bin/sh\nprintf '%s\\n' " + repr(line) + "\n")
        jc.chmod(0o755)

        _home, _state, env = make_env(self.root, extra={"PATH": str(fake_bin) + ":" + os.environ.get("PATH", "")})
        for run_idx in range(3):
            run = subprocess.run(
                [sys.executable, str(COLLECT), "--meter-host", "localhost", "--window", "360", "--print"],
                env=env, capture_output=True, text=True, check=True, timeout=20,
            )
            data = json.loads(run.stdout)
            self.assertEqual(data["local"]["total"], 100, f"run {run_idx + 1} doubled cursorless journal")

    def test_col05_widening_window_keeps_older_tokens_and_narrow_since_forces_reread(self):
        fake_bin = self.root / "bin"
        fake_bin.mkdir()
        log_file = self.root / "jc-invocations.log"
        old_ms = NOW_MS - 3 * HOUR
        recent_ms = NOW_MS - 10 * MIN
        entries = [
            (old_ms // 1000, self._meter_line(old_ms, 300, 200)),
            (recent_ms // 1000, self._meter_line(recent_ms, 60, 40)),
        ]
        entries_json = json.dumps(entries)
        jc = fake_bin / "journalctl"
        jc.write_text(
            "#!/usr/bin/env python3\n"
            "import json, sys\n"
            "args = sys.argv[1:]\n"
            f"open({str(log_file)!r}, 'a').write(' '.join(args) + '\\n')\n"
            f"entries = json.loads({entries_json!r})\n"
            "if '--after-cursor' in args:\n"
            "    print('-- cursor: c1')\n"
            "    sys.exit(0)\n"
            "since = 0\n"
            "if '--since' in args:\n"
            "    v = args[args.index('--since') + 1]\n"
            "    since = int(v.lstrip('@'))\n"
            "for sec, line in entries:\n"
            "    if sec >= since:\n"
            "        print(line)\n"
            "print('-- cursor: c1')\n"
        )
        jc.chmod(0o755)

        _home, state, env = make_env(self.root, extra={"PATH": str(fake_bin) + ":" + os.environ.get("PATH", "")})
        # Run 1: narrow 60-minute window.
        r1 = json.loads(subprocess.run(
            [sys.executable, str(COLLECT), "--meter-host", "localhost", "--window", "60", "--print"],
            env=env, capture_output=True, text=True, check=True, timeout=20,
        ).stdout)
        self.assertEqual(r1["local"]["total"], 100)
        cache_path = state / "omarchy" / "burnbar" / "scan-cache.json"
        cached = json.loads(cache_path.read_text())
        jkey = "journal:localhost:ollama-meter"
        self.assertIn("since", cached["files"][jkey])

        # Run 2: widen to 360 minutes -> older 500-token request must appear.
        r2 = json.loads(subprocess.run(
            [sys.executable, str(COLLECT), "--meter-host", "localhost", "--window", "360", "--print"],
            env=env, capture_output=True, text=True, check=True, timeout=20,
        ).stdout)
        self.assertEqual(r2["local"]["total"], 600)

        # Now simulate a narrow cached "since" with only the recent 100-token point:
        # widening to 360 minutes must force a cold --since re-read (not --after-cursor)
        # and must not double the recent point.
        cached = json.loads(cache_path.read_text())
        cached["files"][jkey]["since"] = NOW_MS - HOUR
        cached["files"][jkey]["points"] = [[recent_ms, 100, "", "llama3.2:3b", [60, 0, 40, 0]]]
        cache_path.write_text(json.dumps(cached))
        log_file.write_text("")

        r3 = json.loads(subprocess.run(
            [sys.executable, str(COLLECT), "--meter-host", "localhost", "--window", "360", "--print"],
            env=env, capture_output=True, text=True, check=True, timeout=20,
        ).stdout)
        self.assertEqual(r3["local"]["total"], 600)
        invocations = log_file.read_text()
        self.assertIn("--since", invocations)
        self.assertNotIn("--after-cursor", invocations)

    def test_col12_no_local_clears_cached_journal_and_keeps_ledger(self):
        _home, state, env = make_env(self.root)
        burnbar_dir = state / "omarchy" / "burnbar"
        burnbar_dir.mkdir(parents=True)
        j = self.root / "journal.txt"
        j.write_text(self._meter_line(NOW_MS - 60_000, 100, 24) + "\n")
        (burnbar_dir / "local-usage.jsonl").write_text(
            json.dumps({"ts": NOW_MS - 30_000, "source": "hex", "model": "chat", "prompt": 300, "output": 200}) + "\n"
        )

        env1 = dict(env, BURNBAR_METER_JOURNAL=str(j))
        r1 = json.loads(subprocess.run(
            [sys.executable, str(COLLECT), "--window", "360", "--print"],
            env=env1, capture_output=True, text=True, check=True, timeout=20,
        ).stdout)
        self.assertEqual(r1["local"]["total"], 624)
        cache_path = burnbar_dir / "scan-cache.json"
        self.assertIn("journal:localhost:ollama-meter", json.loads(cache_path.read_text())["files"])

        r2 = json.loads(subprocess.run(
            [sys.executable, str(COLLECT), "--window", "360", "--no-local", "--print"],
            env=env1, capture_output=True, text=True, check=True, timeout=20,
        ).stdout)
        self.assertFalse(r2["local"]["available"])
        self.assertEqual(r2["local"]["total"], 500, "stale journal points must not leak under --no-local")
        self.assertEqual(r2["hex"]["total"], 500)
        self.assertNotIn("journal:localhost:ollama-meter", json.loads(cache_path.read_text())["files"])


class TestCol06WindowIdAndSlack(unittest.TestCase):
    def setUp(self):
        self.ns = load_funcs(
            ["parse_iso_ms", "window_ms_for", "window_id", "pace_for", "with_pace",
             "thin_samples", "gift_reset_at", "burndown_series", "recent_rate_per_hour",
             "local_midnight_ms"],
            ["GIFT_MIN_DROP", "GIFT_ID_SLACK_MS", "SERIES_MAX_POINTS",
             "RATE_WINDOW_MS", "RATE_WINDOW_SHARE", "RATE_MIN_SPAN_MS",
             "DAILY_MIN_WINDOW_MS", "SAMPLE_MIN_GAP_MS"],
            {"now_ms": NOW_MS, "PACE": {"samples": {}, "next": []}},
        )

    def test_window_id_rounds_to_nearest_minute_across_boundary(self):
        wid = self.ns["window_id"]
        exact_min = (NOW_MS // MIN) * MIN
        self.assertEqual(wid(exact_min - 20), exact_min)
        self.assertEqual(wid(exact_min + 20), exact_min)
        self.assertEqual(wid(exact_min - 29_999), exact_min)
        self.assertEqual(wid(exact_min + 29_999), exact_min)
        self.assertEqual(wid(0), 0)
        self.assertEqual(wid(-1000), 0)

    def test_slack_matching_consistent_across_pace_series_rate_midnight_thin_and_with_pace(self):
        wid = self.ns["window_id"]
        resets = wid(NOW_MS + 3 * DAY)
        jittered = resets - MIN  # 1 minute off, inside GIFT_ID_SLACK_MS
        prev_window = resets - 7 * DAY
        midnight = self.ns["local_midnight_ms"]()

        # Midnight sample, rate samples, and older window sample
        pts = [
            (NOW_MS - 8 * DAY, 0.90, prev_window),
            (midnight - MIN, 0.20, jittered),
            (NOW_MS - 2 * HOUR, 0.25, jittered),
            (NOW_MS - HOUR, 0.35, resets),
            (NOW_MS, 0.45, jittered),
        ]
        self.ns["PACE"]["samples"]["claude|Quota"] = pts
        # Unlabelled window: must exclude jittered from prev_resets and infer 7-day window from prev_window!
        row = {"label": "Quota", "percent": 0.45, "resetsAt": iso(resets)}
        p = self.ns["pace_for"](row, "claude|Quota", True)
        self.assertEqual(p["windowMs"], 7 * DAY)
        self.assertAlmostEqual(p["ratePerHour"], 0.10, places=5)
        self.assertAlmostEqual(p["todayUsed"], 0.25, places=5)
        # Series includes the jittered samples from this window, excludes prev_window (0.90).
        self.assertTrue(all(y <= 0.45 + 1e-9 for _, y in p["series"]))
        self.assertGreaterEqual(len(p["series"]), 4)

        # thin_samples treats jittered reset as same window.
        thinned = self.ns["thin_samples"]([
            (NOW_MS - 20_000, 0.45, resets),
            (NOW_MS - 10_000, 0.45, jittered),
        ])
        self.assertEqual(len(thinned), 1)

        # with_pace does not emit a new-window sample on 1-minute jitter.
        self.ns["PACE"]["samples"]["claude|Quota"] = [(NOW_MS - 10_000, 0.45, jittered)]
        self.ns["PACE"]["next"] = []
        self.ns["with_pace"]({"limits": [{"label": "Quota", "percent": 0.45, "resetsAt": iso(resets)}]}, "claude")
        self.assertEqual(self.ns["PACE"]["next"], [])


class TestCol07HexHardening(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)

    def test_hex_samples_invalid_utf8_and_bools_and_corrupt_probe_cache(self):
        _StubHTTPHandler.hits = []
        _StubHTTPHandler.routes = {
            "/api/ps": {"models": [{"name": "m1", "size_vram": 10_000_000_000, "context_length": 4096}]},
            "/api/tags": {"models": [{"size": 10_000_000_000}]},
            "/api/version": {"version": "1.2.3"},
        }
        server = HTTPServer(("127.0.0.1", 0), _StubHTTPHandler)
        url = "http://127.0.0.1:%d" % server.server_address[1]
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(lambda: (server.shutdown(), server.server_close()))

        _home, state, env = make_env(self.root)
        burnbar_dir = state / "omarchy" / "burnbar"
        burnbar_dir.mkdir(parents=True)

        # Corrupt hex-samples.jsonl with invalid UTF-8 and bool ts/gb plus one valid sample.
        samples_path = burnbar_dir / "hex-samples.jsonl"
        samples_path.write_bytes(
            b"\xff\xfe\x80\n"
            + (json.dumps({"ts": True, "gb": 99.0, "names": ["bad"]}) + "\n").encode()
            + (json.dumps({"ts": NOW_MS - 20_000, "gb": True, "names": ["bad"]}) + "\n").encode()
            + (json.dumps({"ts": NOW_MS - 15_000, "gb": 12.5, "names": ["m0"]}) + "\n").encode()
        )
        # Corrupt hex-probe.json with fresh timestamp but bad loaded/inv shapes.
        (burnbar_dir / "hex-probe.json").write_text(json.dumps({
            "url": url, "at": NOW_MS - 1000, "online": True, "error": "",
            "loaded": ["bad", {"vramGb": True}], "inv": "not-a-dict", "usage": {},
        }))

        run = subprocess.run(
            [sys.executable, str(COLLECT), "--no-local", "--hex-url", url, "--print"],
            env=env, capture_output=True, text=True, check=True, timeout=20,
        )
        data = json.loads(run.stdout)
        fleet = data["hex"]["fleet"]
        self.assertEqual(fleet["samples"], 2)  # 1 valid prior + 1 fresh sample
        self.assertEqual(fleet["peakGb"], 12.5)
        self.assertEqual(fleet["residentGb"], 10.0)
        self.assertEqual(fleet["installed"], 1)
        self.assertIn("/api/ps", _StubHTTPHandler.hits, "corrupt cached probe must be invalidated")

        # Direct hex_fleet resilience against malformed state dict.
        ns = load_funcs(
            ["hex_fleet"],
            ["HEX_SAMPLE_GAP_MS"],
            {"HEX_SAMPLES_FILE": self.root / "missing", "hex_new_sample": None,
             "in_window": lambda _t: True, "bucket_for": lambda _t: None},
        )
        direct = ns["hex_fleet"]({"loaded": ["junk", {"vramGb": True}, {"vramGb": float("nan")}, {"vramGb": 4.2}],
                                  "inv": "not-a-dict"})
        self.assertEqual(direct["residentGb"], 4.2)
        self.assertEqual(direct["installed"], 0)


class TestCol08GrokBadTimestamps(unittest.TestCase):
    def test_overflow_nan_zero_bool_timestamps_do_not_discard_valid_prompts(self):
        ns = load_funcs(
            ["grok_points_from_updates", "count"],
            ["MAX_TOKENS", "MALFORMED"],
            {"prune": lambda pts: pts, "grok_model_for": lambda _p: "grok"},
        )
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp) / "updates.jsonl"
            lines = [
                '{"params":{"_meta":{"promptId":"bad1","turnStartMs":1e999,"totalTokens":100}}}',
                '{"params":{"_meta":{"promptId":"bad2","turnStartMs":NaN,"totalTokens":100}}}',
                '{"params":{"_meta":{"promptId":"bad3","turnStartMs":0,"totalTokens":100}}}',
                '{"params":{"_meta":{"promptId":"bad4","turnStartMs":true,"totalTokens":100}}}',
                json.dumps({"params": {"_meta": {"promptId": "good", "turnStartMs": NOW_MS - 5000, "totalTokens": 1000}}}),
                json.dumps({"params": {"_meta": {"promptId": "good", "turnStartMs": NOW_MS - 4000, "totalTokens": 2500}}}),
            ]
            p.write_text("\n".join(lines) + "\n")
            pts = ns["grok_points_from_updates"](p)
        self.assertEqual(len(pts), 1)
        self.assertEqual(pts[0][1], 1500)
        self.assertEqual(pts[0][2], "good")


class TestCol09WithPaceFrozenAndSnapshot(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.path = Path(self.tmp.name) / "limit-samples.jsonl"
        self.ns = load_funcs(
            ["with_pace", "thin_samples", "load_samples", "save_samples",
             "write_atomic", "window_id", "parse_iso_ms"],
            ["SAMPLE_MAX_AGE_MS", "SAMPLE_MIN_GAP_MS", "FUTURE_SLACK_MS",
             "MALFORMED", "SAMPLES_DIRTY", "GIFT_ID_SLACK_MS"],
            {"now_ms": NOW_MS, "SAMPLES_FILE": self.path,
             "PACE": {"samples": {}, "next": []}, "pace_for": lambda *a, **k: {}},
        )
        self.future = self.ns["window_id"](NOW_MS + 5 * DAY)

    def _tick(self, at, pct, live=True, measured_at=0, resets=None):
        self.ns["now_ms"] = at
        self.ns["PACE"]["samples"] = self.ns["load_samples"]()
        self.ns["PACE"]["next"] = []
        payload = {
            "limitsLive": live,
            "limitsMeasuredAt": measured_at or at,
            "limits": [{"label": "Weekly (7-day)", "percent": pct, "resetsAt": iso(resets or self.future)}],
        }
        self.ns["with_pace"](payload, "claude")
        self.ns["save_samples"]()

    def test_snapshot_row_skips_gap_samples_but_records_real_changes(self):
        self._tick(NOW_MS, 0.30, live=False)
        self._tick(NOW_MS + 6 * MIN, 0.30, live=False)
        self._tick(NOW_MS + 12 * MIN, 0.30, live=False)
        self.assertEqual(len(self.path.read_text().splitlines()), 1)
        self._tick(NOW_MS + 18 * MIN, 0.35, live=False)
        self.assertEqual(len(self.path.read_text().splitlines()), 2)
        self._tick(NOW_MS + 19 * MIN, 0.35, live=False, resets=self.future + 7 * DAY)
        self.assertEqual(len(self.path.read_text().splitlines()), 3)

    def test_frozen_live_probe_skips_gap_samples_until_remeasured_or_changed(self):
        self._tick(NOW_MS, 0.40, live=True, measured_at=NOW_MS)
        # Probe frozen at NOW_MS: no synthetic flat gap samples.
        self._tick(NOW_MS + 10 * MIN, 0.40, live=True, measured_at=NOW_MS)
        self._tick(NOW_MS + 20 * MIN, 0.40, live=True, measured_at=NOW_MS)
        self.assertEqual(len(self.path.read_text().splitlines()), 1)
        # Fresh probe reading at NOW_MS + 25 min: gap sample IS recorded.
        self._tick(NOW_MS + 25 * MIN, 0.40, live=True, measured_at=NOW_MS + 25 * MIN)
        self.assertEqual(len(self.path.read_text().splitlines()), 2)
        # A delayed sample cannot turn a stale measurement into new usage.
        self._tick(NOW_MS + 26 * MIN, 0.42, live=True, measured_at=NOW_MS)
        self.assertEqual(len(self.path.read_text().splitlines()), 2)
        self._tick(NOW_MS + 27 * MIN, 0.42, live=True, measured_at=NOW_MS + 27 * MIN)
        self.assertEqual(len(self.path.read_text().splitlines()), 3)


class TestCol10BucketForFutureSlack(unittest.TestCase):
    def test_clock_skewed_point_inside_future_slack_lands_in_newest_bucket(self):
        with tempfile.TemporaryDirectory() as tmp:
            # Pin 5 seconds before a 30-minute bucket boundary.
            bucket_ms = 30 * MIN
            pinned = ((NOW_MS // bucket_ms) + 1) * bucket_ms - 5 * SEC
            home, _state, env = make_env(Path(tmp), now_ms=pinned)
            proj = home / ".claude" / "projects" / "p"
            proj.mkdir(parents=True)
            rows = [
                # 15 seconds ahead of now -> 10 seconds past the bucket edge, inside FUTURE_SLACK_MS.
                {"timestamp": iso(pinned + 15 * SEC),
                 "message": {"id": "m_skew", "model": "claude-test", "usage": {"output_tokens": 500}}},
                # 120 seconds ahead -> outside FUTURE_SLACK_MS, must be ignored.
                {"timestamp": iso(pinned + 120 * SEC),
                 "message": {"id": "m_far", "model": "claude-test", "usage": {"output_tokens": 999}}},
            ]
            (proj / "s.jsonl").write_text("".join(json.dumps(r) + "\n" for r in rows))
            data = json.loads(subprocess.run(
                [sys.executable, str(COLLECT), "--no-local", "--window", "360", "--buckets", "12", "--print"],
                env=env, capture_output=True, text=True, check=True, timeout=20,
            ).stdout)
        self.assertEqual(data["claude"]["total"], 500)
        self.assertEqual(data["buckets"][-1]["claude"], 500)
        self.assertEqual(sum(b["claude"] for b in data["buckets"]), 500)


class TestCol11CodexFirstTotalOnly(unittest.TestCase):
    def test_first_token_count_with_total_only_is_counted_and_refresh_deduped(self):
        ns = load_funcs(
            ["codex_extract", "codex_usage", "count", "parse_ts"],
            ["MAX_TOKENS", "MALFORMED"],
        )
        extract = ns["codex_extract"]
        state = {}
        ev1 = json.dumps({
            "timestamp": iso(NOW_MS - 60_000),
            "payload": {"type": "token_count", "info": {
                "total_token_usage": {"input_tokens": 500, "cached_input_tokens": 100, "output_tokens": 50},
            }},
        })
        ev2_dup = json.dumps({
            "timestamp": iso(NOW_MS - 50_000),
            "payload": {"type": "token_count", "info": {
                "total_token_usage": {"input_tokens": 500, "cached_input_tokens": 100, "output_tokens": 50},
            }},
        })
        ev3 = json.dumps({
            "timestamp": iso(NOW_MS - 40_000),
            "payload": {"type": "token_count", "info": {
                "total_token_usage": {"input_tokens": 700, "cached_input_tokens": 150, "output_tokens": 80},
            }},
        })
        p1 = extract(ev1, state)
        self.assertIsNotNone(p1)
        self.assertEqual(p1[1], 450)
        self.assertEqual(p1[4], [400, 0, 50, 100])
        self.assertIsNone(extract(ev2_dup, state))
        p3 = extract(ev3, state)
        self.assertIsNotNone(p3)
        self.assertEqual(p3[1], 180)
        self.assertEqual(p3[4], [150, 0, 30, 50])


class TestCol13AgyPrefilterAndModelSelection(unittest.TestCase):
    def setUp(self):
        self.ns = load_funcs(
            ["agy_extract", "agy_model_key", "count", "parse_ts"],
            ["RE_AGY_MODEL_SEL", "MAX_TOKENS", "MALFORMED"],
        )
        self.extract = self.ns["agy_extract"]

    def test_prefilter_admits_model_name_and_model_id_lines(self):
        state = {}
        self.assertIsNone(self.extract(json.dumps({"model_name": "Gemini 4 Pro"}), state))
        self.assertEqual(state.get("model"), "gemini-4-pro")
        pt = self.extract(json.dumps({
            "created_at": iso(NOW_MS - 10_000), "input_tokens": 100, "output_tokens": 50,
        }), state)
        self.assertEqual(pt[3], "gemini-4-pro")

        self.assertIsNone(self.extract(json.dumps({"model_id": "gemini-4-flash"}), state))
        self.assertEqual(state.get("model"), "gemini-4-flash")

    def test_model_step_prose_cannot_hijack_model_selection(self):
        state = {}
        self.extract(json.dumps({
            "source": "USER_EXPLICIT",
            "content": "The user changed setting `Model Selection` from None to Gemini 4 Neon (High).",
        }), state)
        self.assertEqual(state["model"], "gemini-4-neon-high")
        pt = self.extract(json.dumps({
            "source": "MODEL",
            "created_at": iso(NOW_MS - 10_000),
            "content": "In the parser, `Model Selection` to Fake Model. is matched.",
            "input_tokens": 200, "output_tokens": 100,
        }), state)
        self.assertEqual(pt[3], "gemini-4-neon-high")
        self.assertEqual(state["model"], "gemini-4-neon-high")


class TestCol14MiscHardening(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)

    def test_save_samples_clears_corrupt_or_expired_only_file(self):
        path = self.root / "limit-samples.jsonl"
        old = json.dumps({"ts": NOW_MS - 64 * DAY, "key": "claude|w", "pct": 0.5, "resets": NOW_MS - 50 * DAY})
        path.write_text("not json\n" + old + "\n")
        ns = load_funcs(
            ["thin_samples", "load_samples", "save_samples", "write_atomic"],
            ["SAMPLE_MAX_AGE_MS", "SAMPLE_MIN_GAP_MS", "FUTURE_SLACK_MS",
             "MALFORMED", "SAMPLES_DIRTY", "GIFT_ID_SLACK_MS"],
            {"now_ms": NOW_MS, "SAMPLES_FILE": path, "PACE": {"samples": {}, "next": []}},
        )
        ns["PACE"]["samples"] = ns["load_samples"]()
        self.assertTrue(ns["SAMPLES_DIRTY"])
        ns["save_samples"]()
        self.assertEqual(path.read_text(), "")
        # Next tick sees a clean file and is no longer dirty.
        ns["PACE"]["samples"] = ns["load_samples"]()
        self.assertFalse(ns["SAMPLES_DIRTY"])

    def test_scan_caps_read_to_stat_size_on_concurrent_append(self):
        ns = load_funcs(
            ["_scan", "valid_entry", "valid_point", "prune", "read_tail"],
            ["PRUNE_MS", "TAIL_BYTES"],
            {"now_ms": NOW_MS, "scan_floor": NOW_MS - HOUR, "cache": {}, "next_cache": {}},
        )
        real_path = self.root / "t.jsonl"
        line1 = "first\n"
        line2 = "second\n"
        real_path.write_text(line1 + line2)

        class GrowingPath:
            """Emulates a file that grew between stat() and open().read()."""
            def __str__(self):
                return str(real_path)

            def stat(self):
                st = real_path.stat()
                return types.SimpleNamespace(st_size=len(line1), st_mtime=st.st_mtime)

            def open(self, mode="rb"):
                return real_path.open(mode)

        seen = []

        def extract(line, _state):
            seen.append(line)
            return [NOW_MS - 1000, 10, "", "m", [10, 0, 0, 0]]

        pts = ns["_scan"](GrowingPath(), extract, use_cache=True)
        self.assertEqual(seen, ["first"])
        self.assertEqual(len(pts), 1)
        entry = ns["next_cache"][str(real_path)]
        self.assertLessEqual(entry["offset"], entry["size"])
        self.assertIsNotNone(ns["valid_entry"](entry))

    def test_kimi_backward_clock_step_and_write_atomic_usage(self):
        out = self.root / "state"
        out.mkdir()
        writes = []
        calls = []

        def opener(req, timeout=0):
            calls.append(req.full_url)
            if req.full_url.endswith("/me"):
                return io.BytesIO(json.dumps({"user_level_name": "Pro", "email": "u@example.com"}).encode())
            return io.BytesIO(json.dumps({
                "usages": {"limit_month_total": {"used_ratio": 0.1, "reset_time": "2099-01-01T00:00:00Z"}},
            }).encode())

        ns = load_funcs(
            ["kimi_recently_tried", "kimi_note_try", "kimi_window_label", "kimi_limits_from_usages",
             "refresh_kimi_usage", "refresh_kimi_plan", "write_atomic", "clean_account"],
            ["KIMI_USAGE_TTL_MS", "KIMI_PLAN_TTL_MS", "KIMI_RETRY_MS", "MALFORMED", "ACCOUNT_MAX"],
            {"now_ms": NOW_MS, "OUT_DIR": out, "kimi_api_key": lambda: "k"},
        )
        orig_write = ns["write_atomic"]

        def spy_write(target, text):
            writes.append(target.name)
            return orig_write(target, text)

        ns["write_atomic"] = spy_write
        ns["urllib"] = types.SimpleNamespace(
            request=types.SimpleNamespace(
                Request=lambda url, headers=None: types.SimpleNamespace(full_url=url, headers=headers or {}),
                urlopen=opener,
            ),
            error=urllib.error,
        )

        # Future timestamps from a backward NTP clock step must not wedge backoff or TTL.
        (out / "kimi-usage.tried").write_text(str(NOW_MS + 60_000))
        (out / "kimi-plan.tried").write_text(str(NOW_MS + 60_000))
        self.assertFalse(ns["kimi_recently_tried"]("kimi-usage"))
        self.assertFalse(ns["kimi_recently_tried"]("kimi-plan"))

        (out / "kimi-usage.json").write_text(json.dumps({"limits": [], "measuredAt": NOW_MS + 60_000}))
        (out / "kimi-plan.json").write_text(json.dumps({"tier": "Old", "account": "a", "measuredAt": NOW_MS + 60_000}))
        ns["refresh_kimi_usage"]()
        ns["refresh_kimi_plan"]()
        self.assertEqual(len(calls), 2)
        self.assertEqual(sorted(writes), ["kimi-plan.json", "kimi-usage.json"])
        self.assertEqual(stat.S_IMODE((out / "kimi-usage.json").stat().st_mode), 0o600)
        self.assertEqual(stat.S_IMODE((out / "kimi-plan.json").stat().st_mode), 0o600)

    def test_hex_samples_file_created_with_0600_permissions(self):
        _StubHTTPHandler.hits = []
        _StubHTTPHandler.routes = {
            "/api/ps": {"models": [{"name": "m1", "size_vram": 4_000_000_000}]},
            "/api/tags": {"models": []},
            "/api/version": {"version": "1.0.0"},
        }
        server = HTTPServer(("127.0.0.1", 0), _StubHTTPHandler)
        url = "http://127.0.0.1:%d" % server.server_address[1]
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(lambda: (server.shutdown(), server.server_close()))

        _home, state, env = make_env(self.root)
        subprocess.run(
            [sys.executable, str(COLLECT), "--no-local", "--hex-url", url],
            env=env, check=True, capture_output=True, timeout=20,
        )
        samples = state / "omarchy" / "burnbar" / "hex-samples.jsonl"
        self.assertTrue(samples.exists())
        self.assertEqual(stat.S_IMODE(samples.stat().st_mode), 0o600)

    def test_unit_missing_passes_double_dash_before_unit(self):
        seen_cmds = []

        def fake_run(cmd, **_kwargs):
            seen_cmds.append(cmd)
            return types.SimpleNamespace(returncode=0, stdout="not-found\n")

        ns = load_funcs(
            ["unit_missing"],
            extra={
                "ssh_command": lambda argv: list(argv),
                "subprocess": types.SimpleNamespace(run=fake_run, SubprocessError=subprocess.SubprocessError),
            },
        )
        self.assertTrue(ns["unit_missing"]("-weird-unit"))
        self.assertEqual(seen_cmds, [["systemctl", "show", "-p", "LoadState", "--value", "--", "-weird-unit"]])


class TestHexGpuTelemetry(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)

    def test_fetch_hex_usage_parses_and_bounds_optional_gpu_block(self):
        class Handler(BaseHTTPRequestHandler):
            payload = {}

            def do_GET(self):
                body = json.dumps(self.payload).encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, *_args):
                pass

        server = HTTPServer(("127.0.0.1", 0), Handler)
        url = "http://127.0.0.1:%d" % server.server_address[1]
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(lambda: (server.shutdown(), server.server_close()))

        ns = load_funcs(["fetch_hex_usage"], extra={"WINDOW_MIN": 360, "HEX_PROBE_TIMEOUT_S": 3})

        # 1. Valid v1 payload with full gpu block
        Handler.payload = {
            "v": 1,
            "total": {"requests": 560, "errors": 4, "prompt": 1_200_000, "output": 145_000},
            "tokPerSec": 34.56,
            "inflight": 2,
            "lastAt": NOW_MS - 5_000,
            "byModel": {"model-a": {"requests": 500, "tokens": 1_300_000}},
            "byClient": {"client-a": {"requests": 500, "tokens": 1_300_000}},
            "gpu": {
                "busyPct": 92,
                "avgBusyPct": 68,
                "vramUsedGb": 27.14,
                "vramTotalGb": 82.0,
                "tempC": 63.44,
                "powerW": 112.56,
            },
        }
        got = ns["fetch_hex_usage"](url)
        self.assertEqual(got["requests"], 560)
        self.assertEqual(got["errors"], 4)
        self.assertEqual(got["tokPerSec"], 34.6)
        self.assertEqual(got["gpu"], {
            "busyPct": 92,
            "avgBusyPct": 68,
            "vramUsedGb": 27.1,
            "vramTotalGb": 82.0,
            "tempC": 63.4,
            "powerW": 112.6,
        })

        # 2. Valid v1 payload without gpu omits gpu key cleanly
        Handler.payload = {
            "v": 1,
            "total": {"requests": 10, "errors": 0, "prompt": 100, "output": 50},
        }
        got_no_gpu = ns["fetch_hex_usage"](url)
        self.assertEqual(got_no_gpu["requests"], 10)
        self.assertNotIn("gpu", got_no_gpu)

        # 3. Malformed gpu fields are bounded/dropped cleanly
        Handler.payload = {
            "v": 1,
            "total": {"requests": 5, "errors": 0, "prompt": 50, "output": 25},
            "gpu": {"busyPct": True, "tempC": 50},
        }
        self.assertNotIn("gpu", ns["fetch_hex_usage"](url))

        Handler.payload = {
            "v": 1,
            "total": {"requests": 5, "errors": 0, "prompt": 50, "output": 25},
            "gpu": {"busyPct": 45, "vramUsedGb": -5, "tempC": 999, "powerW": 99999},
        }
        self.assertEqual(ns["fetch_hex_usage"](url)["gpu"], {"busyPct": 45, "avgBusyPct": 45})

    def test_collector_merges_remote_gpu_vram_and_busy_into_hex_fleet(self):
        class Handler(BaseHTTPRequestHandler):
            def do_GET(self):
                if self.path.startswith("/api/ps"):
                    body = {"models": [{"name": "m1:7b", "size_vram": 15_000_000_000}]}
                elif self.path.startswith("/api/tags"):
                    body = {"models": [{"name": "m1:7b", "size": 15_000_000_000}]}
                elif self.path.startswith("/api/version"):
                    body = {"version": "0.18.0"}
                elif self.path.startswith("/_meter/usage"):
                    body = {
                        "v": 1,
                        "total": {"requests": 80, "errors": 1, "prompt": 100_000, "output": 20_000},
                        "tokPerSec": 41.2,
                        "inflight": 1,
                        "lastAt": NOW_MS - 2_000,
                        "byModel": {"m1:7b": {"requests": 80, "tokens": 120_000}},
                        "byClient": {"stream-client": {"requests": 75, "tokens": 115_000}},
                        "gpu": {
                            "busyPct": 100,
                            "avgBusyPct": 72,
                            "vramUsedGb": 27.4,
                            "vramTotalGb": 82.0,
                            "tempC": 64.0,
                            "powerW": 108.5,
                        },
                    }
                else:
                    self.send_response(404)
                    self.end_headers()
                    return
                raw = json.dumps(body).encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(raw)))
                self.end_headers()
                self.wfile.write(raw)

            def log_message(self, *_args):
                pass

        server = HTTPServer(("127.0.0.1", 0), Handler)
        url = "http://127.0.0.1:%d" % server.server_address[1]
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(lambda: (server.shutdown(), server.server_close()))

        _home, state, env = make_env(self.root)
        run = subprocess.run(
            [sys.executable, str(COLLECT), "--no-local", "--hex-url", url, "--print"],
            env=env, check=True, capture_output=True, text=True, timeout=20,
        )
        data = json.loads(run.stdout)
        hx = data["hex"]
        self.assertEqual(hx["all"]["gpu"]["busyPct"], 100)
        self.assertEqual(hx["all"]["gpu"]["avgBusyPct"], 72)
        self.assertEqual(hx["all"]["gpu"]["vramUsedGb"], 27.4)
        self.assertEqual(hx["all"]["byClient"]["stream-client"]["tokens"], 115_000)
        self.assertEqual(hx["fleet"]["residentGb"], 15.0)
        self.assertEqual(hx["fleet"]["peakGb"], 27.4)
        self.assertEqual(hx["fleet"]["gpuAvgPct"], 72)

        samples_file = state / "omarchy" / "burnbar" / "hex-samples.jsonl"
        sample_rec = json.loads(samples_file.read_text().strip().splitlines()[-1])
        self.assertEqual(sample_rec["gb"], 27.4)
        self.assertEqual(sample_rec["gpuPct"], 72)

    def test_hex_probe_keeps_meter_usage_when_api_ps_returns_500(self):
        class Handler(BaseHTTPRequestHandler):
            def do_GET(self):
                if self.path.startswith("/api/ps"):
                    self.send_response(500)
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
                if self.path.startswith("/_meter/usage"):
                    raw = json.dumps({
                        "v": 1,
                        "total": {"requests": 42, "errors": 0, "prompt": 10000, "output": 2000},
                        "gpu": {"busyPct": 55, "avgBusyPct": 40, "vramUsedGb": 14.2},
                    }).encode("utf-8")
                    self.send_response(200)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(raw)))
                    self.end_headers()
                    self.wfile.write(raw)
                    return
                self.send_response(404)
                self.end_headers()

            def log_message(self, *_args):
                pass

        server = HTTPServer(("127.0.0.1", 0), Handler)
        url = "http://127.0.0.1:%d" % server.server_address[1]
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(lambda: (server.shutdown(), server.server_close()))

        _home, _state, env = make_env(self.root)
        run = subprocess.run(
            [sys.executable, str(COLLECT), "--no-local", "--hex-url", url, "--print"],
            env=env, check=True, capture_output=True, text=True, timeout=20,
        )
        hx = json.loads(run.stdout)["hex"]
        self.assertFalse(hx["box"]["online"])
        self.assertIn("500", hx["box"]["error"])
        self.assertEqual(hx["all"]["requests"], 42)
        self.assertEqual(hx["all"]["gpu"]["busyPct"], 55)


class InsightsTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.home, state, self.env = make_env(self.root)
        self.out = state / "omarchy/burnbar"
        self.out.mkdir(parents=True)
        self.usage = state / "omarchy/agents/usage"
        self.usage.mkdir(parents=True)
        self.row = {"label": "Weekly (7-day)", "percent": .15, "resetsAt": iso(NOW_MS + 7 * DAY - 4 * HOUR)}
        self.record = {"limits": [self.row], "updatedAt": iso(NOW_MS - MIN)}
        (self.usage / "codex.json").write_text(json.dumps(self.record))

    def collect(self):
        run = subprocess.run([sys.executable, str(COLLECT), "--independent", "--no-local", "--print"],
                             timeout=9, check=True, capture_output=True, env=self.env)
        return json.loads(run.stdout)

    def test_stalled_provider_does_not_block_other_results(self):
        (self.home / ".claude.json").parent.mkdir(exist_ok=True)
        os.mkfifo(self.home / ".claude.json")
        result = self.collect()
        self.assertEqual(result["delayed"], ["claude"])
        self.assertAlmostEqual(result["codex"]["limits"][0]["percent"], .15)
        self.assertIn("Delayed", result["claude"]["limitsStatus"])

    def test_history_cold_warm_append_and_replace(self):
        path = self.out / "limit-samples.jsonl"
        yesterday = NOW_MS - DAY
        key = "codex|Weekly (7-day)"
        def sample(t, p):
            return json.dumps(dict(ts=t, key=key, pct=p, resets=NOW_MS - 4 * HOUR)) + "\n"
        path.write_text(sample(yesterday - 5 * MIN, .3) + sample(yesterday, .45))
        first = self.collect()
        self.assertEqual(first["historyRead"], "rebuild")
        self.assertAlmostEqual(first["comparisons"][key][0][0]["used"], .15)
        self.assertEqual(first["comparisons"][key][0][1]["used"], -1)
        self.assertEqual(self.collect()["historyRead"], "append")
        warm = self.collect()
        self.assertEqual(warm["historyRead"], "cached")
        self.assertEqual(warm["comparisons"], first["comparisons"])
        self.assertEqual((self.out / "quota-index.sqlite").stat().st_mode & 0o077, 0)
        path.write_text(sample(yesterday, .1))
        self.assertEqual(self.collect()["historyRead"], "rebuild")
        self.assertNotIn(key, self.collect()["comparisons"])

    def test_independent_and_serial_share_the_same_grid(self):
        self.env["BURNBAR_METER_JOURNAL"] = ""
        ledger = self.out / "local-usage.jsonl"
        ledger.write_text(json.dumps({"ts": NOW_MS-1000, "source": "hex", "model": "test",
                                      "prompt": 400, "output": 12}) + "\n")
        serial = json.loads(subprocess.check_output([sys.executable, str(COLLECT), "--no-local", "--print"],
                                                    env=self.env))
        split = self.collect()
        self.assertEqual(serial["buckets"], split["buckets"])
        self.assertEqual(split["local"]["total"], 412)
        self.assertEqual(split["hex"]["total"], 412)
        self.assertEqual(split["offloadShare"], 1)

    def test_missing_agy_tier_requires_one_account_and_two_exact_resets(self):
        ns = load_funcs(["quota_record", "merge_quota", "parse_iso_ms"], extra={"now_ms": NOW_MS})
        key = os.urandom(32)
        short = dict(self.row, label="Session (5-hour)", resetsAt=iso(NOW_MS+HOUR))
        def match(ours="", theirs="Ultra", email="demo@example.invalid", session=short):
            agent = dict(accountLabel="demo@example.invalid", planTier=ours, limitsMeasuredAt=NOW_MS-MIN,
                         limits=[dict(self.row), dict(short)] if session else [dict(self.row)])
            other = dict(agent, planTier=theirs, accountLabel=email, limitsMeasuredAt=NOW_MS,
                         limits=[session, self.row] if session else [self.row])
            local = ns["quota_record"]("agy", agent, key)
            remote = ns["quota_record"]("agy", other, key)
            return ns["merge_quota"](agent, local, remote)
        self.assertTrue(match())
        self.assertTrue(match("Ultra", ""))
        self.assertFalse(match("Basic", "Ultra"))
        self.assertFalse(match(session=None))
        self.assertFalse(match(email="other@example.invalid"))
        self.assertFalse(match(session=dict(short, resetsAt=iso(NOW_MS+HOUR+1))))

    def test_peer_is_atomic_newer_identified_and_never_reexported(self):
        ns = load_funcs(["quota_record", "merge_quota", "synchronize", "parse_iso_ms", "write_atomic"],
                        extra={"now_ms": NOW_MS, "READERS": ["codex"], "OUT_DIR": self.out})
        key = os.urandom(32)
        agent = dict(self.record, accountLabel="demo@example.invalid", _scope="one",
                     limitsLive=True, limitsMeasuredAt=NOW_MS-2*MIN, total=77)
        local = ns["quota_record"]("codex", agent, key)
        remote = ns["quota_record"]("codex", dict(agent, limitsMeasuredAt=NOW_MS,
                                                   limits=[dict(self.row, percent=.27)]), key)
        for label in ("", "API key", "Unknown"):
            self.assertIsNone(ns["quota_record"]("codex", dict(agent, accountLabel=label), key))
        self.assertNotIn("demo", json.dumps(local))
        self.assertNotIn("total", json.dumps(local))
        for variation in ({"accountLabel": "else@example.invalid"}, {"_scope": "two"},
                          {"planTier": "other"}, {"limitsMeasuredAt": NOW_MS+MIN},
                          {"limitsMeasuredAt": NOW_MS-5*MIN},
                          {"limits": [dict(self.row, resetsAt=iso(NOW_MS+DAY))]}):
            candidate = ns["quota_record"]("codex", dict(dict(agent, limitsMeasuredAt=NOW_MS), **variation), key)
            self.assertFalse(ns["merge_quota"](agent, local, candidate))
        for rows in ({}, {"extra": [0, 1]}, {next(iter(local["rows"])): [NOW_MS+7*DAY-4*HOUR, True]}):
            self.assertFalse(ns["merge_quota"](agent, local, dict(remote, rows=rows)))
        self.assertFalse(ns["merge_quota"](agent, dict(local, at=NOW_MS-DAY), dict(remote, at=NOW_MS-HOUR)))
        data = {"codex": agent, "delayed": []}
        ns["synchronize"](data, {"online": True, "readings": {"codex": remote}}, {"key": key.hex()})
        self.assertEqual(agent["limits"][0]["percent"], .27)
        self.assertEqual(agent["total"], 77)
        self.assertEqual(data["sync"]["used"], ["codex"])
        exported = self.out / "quota-share.json"
        self.assertEqual(json.loads(exported.read_text()), {"codex": local})
        self.assertEqual(exported.stat().st_mode & 0o077, 0)


if __name__ == "__main__":
    unittest.main()

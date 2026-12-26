"""OpenCode Go quota collection: parsing, credential hardening, backoff, and secret isolation.

Tests the official https://opencode.ai/inference/go/v1/usage integration:
- rolling (5-hour), weekly (7-day), and monthly meter normalization
- suppression of OpenCode's floating pre-window rolling resetsAt (percent == 0, ~now + 5h)
- credential lookup order (env -> ~/.env -> ~/.local/share/opencode/auth.json)
- hardened file reads (O_NOFOLLOW symlink refusal, FIFO non-blocking refusal, size cap, control-char rejection)
- strict HTTPS redirect allowlist (opencode.ai only, no HTTP downgrade, no userinfo/non-standard port)
- differentiated backoff (5m transient, 1h HTTP 401, 6h HTTP 403 EntitlementError) and mtime-based retry
- secret-leak sentinel assertions across state files, history.json, stdout, and stderr
"""
import ast
import io
import json
import math
import os
import subprocess
import sys
import tempfile
import types
import unittest
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
COLLECT = REPO / "bin" / "burnbar-collect"
SRC = COLLECT.read_text()
NOW = 1_794_800_000_000  # 2026-11-17T06:13:20Z


class FakeResponse:
    def __init__(self, body, url="https://opencode.ai/inference/go/v1/usage"):
        self._buf = io.BytesIO(body)
        self._url = url

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False

    def read(self, n=-1):
        return self._buf.read(n)

    def geturl(self):
        return self._url


class FakeOpenCodeNet:
    def __init__(self):
        self.calls = []
        self.body = b"{}"
        self.url = "https://opencode.ai/inference/go/v1/usage"
        self.error = None

    def open_url(self, req, timeout=5):
        self.calls.append((req.full_url, dict(req.header_items())))
        if self.error is not None:
            raise self.error
        return FakeResponse(self.body, url=self.url)


def load_opencode(home, out_dir, fake=None, now=NOW):
    tree = ast.parse(SRC)
    want_fn = {
        "parse_iso_ms", "norm_percent",
        "_read_regular_file", "_clean_secret",
        "opencode_api_key_with_mtime", "opencode_api_key",
        "_opencode_url_allowed", "opencode_open_url",
        "opencode_read_try", "opencode_recently_tried", "opencode_note_try",
        "opencode_limits_from_usage", "refresh_opencode_usage",
        "with_opencode_limits", "opencode_configured",
    }
    want_cls = {"_OpenCodeRedirectHandler"}
    want_const = {
        "OPENCODE_USAGE_URL", "OPENCODE_USAGE_HOST",
        "OPENCODE_USAGE_TTL_MS", "OPENCODE_RETRY_MS",
        "OPENCODE_AUTH_RETRY_MS", "OPENCODE_ENTITLEMENT_RETRY_MS",
        "OPENCODE_ROLLING_IDLE_SLACK_MS", "OPENCODE_KEY_FILE_MAX",
        "OPENCODE_RESPONSE_MAX", "MALFORMED",
    }
    body = [
        n for n in tree.body
        if isinstance(n, (ast.Import, ast.ImportFrom))
        or (isinstance(n, ast.FunctionDef) and n.name in want_fn)
        or (isinstance(n, ast.ClassDef) and n.name in want_cls)
        or (isinstance(n, ast.Assign) and getattr(n.targets[0], "id", "") in want_const)
    ]
    ns = {}
    exec(compile(ast.Module(body=body, type_ignores=[]), "<opencode>", "exec"), ns)
    ns["HOME"] = home
    ns["OUT_DIR"] = out_dir
    ns["OPENCODE_AUTH_FILE"] = home / ".local" / "share" / "opencode" / "auth.json"
    ns["now_ms"] = now
    if fake is not None:
        ns["opencode_open_url"] = fake.open_url
    return ns


def iso_at(ms):
    import datetime
    return datetime.datetime.fromtimestamp(ms / 1000, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")


class OpenCodeParsingTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        root = Path(self.tmp.name)
        self.ns = load_opencode(root / "home", root / "state")
        self.parse = self.ns["opencode_limits_from_usage"]

    def test_valid_usage_payload_maps_to_three_rows(self):
        payload = {
            "usage": {
                "rolling": {"status": "ok", "percent": 30, "resetsAt": iso_at(NOW + 4 * 3600_000)},
                "weekly": {"status": "rate-limited", "percent": 100, "resetsAt": iso_at(NOW + 3 * 86400_000)},
                "monthly": {"status": "ok", "percent": 50, "resetsAt": iso_at(NOW + 14 * 86400_000)},
            }
        }
        rows = self.parse(payload, now=NOW)
        self.assertEqual([r["label"] for r in rows], ["Session (5-hour)", "Weekly (7-day)", "Monthly"])
        self.assertAlmostEqual(rows[0]["percent"], 0.30)
        self.assertAlmostEqual(rows[1]["percent"], 1.00)
        self.assertAlmostEqual(rows[2]["percent"], 0.50)
        self.assertTrue(rows[0]["resetsAt"].endswith("Z"))
        self.assertTrue(rows[1]["resetsAt"].endswith("Z"))
        self.assertTrue(rows[2]["resetsAt"].endswith("Z"))

    def test_idle_rolling_window_suppresses_floating_five_hour_reset(self):
        """Before the 5h window starts, OpenCode reports percent=0 and resetsAt=now+5h.
        Suppressing resetsAt prevents Burn Bar's pace math from churning samples on every poll."""
        payload = {
            "usage": {
                "rolling": {"status": "ok", "percent": 0, "resetsAt": iso_at(NOW + 5 * 3600_000)},
                "weekly": {"status": "ok", "percent": 12, "resetsAt": iso_at(NOW + 4 * 86400_000)},
                "monthly": {"status": "ok", "percent": 6, "resetsAt": iso_at(NOW + 20 * 86400_000)},
            }
        }
        rows = self.parse(payload, now=NOW)
        self.assertEqual(rows[0]["label"], "Session (5-hour)")
        self.assertEqual(rows[0]["percent"], 0.0)
        self.assertEqual(rows[0]["resetsAt"], "", "idle floating resetsAt must be suppressed")
        self.assertNotEqual(rows[1]["resetsAt"], "", "weekly reset must stay intact")

    def test_active_rolling_window_keeps_resets_at(self):
        payload = {
            "usage": {
                "rolling": {"status": "ok", "percent": 1, "resetsAt": iso_at(NOW + 5 * 3600_000)},
            }
        }
        rows = self.parse(payload, now=NOW)
        self.assertNotEqual(rows[0]["resetsAt"], "", "non-zero usage keeps resetsAt even at minute 1")

    def test_rate_limited_status_floors_percent_to_full(self):
        payload = {
            "usage": {
                "weekly": {"status": "rate-limited", "percent": 99, "resetsAt": iso_at(NOW + 2 * 86400_000)},
            }
        }
        rows = self.parse(payload, now=NOW)
        self.assertEqual(rows[0]["percent"], 1.0)

    def test_clamping_and_malformed_values_are_safe(self):
        payload = {
            "usage": {
                "rolling": {"percent": True, "resetsAt": iso_at(NOW + 3600_000)},
                "weekly": {"percent": 145, "resetsAt": "2026-11-23T00:00:00Z\nINJECT"},
                "monthly": {"percent": -5, "resetsAt": iso_at(NOW + 86400_000)},
            }
        }
        rows = self.parse(payload, now=NOW)
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0]["label"], "Weekly (7-day)")
        self.assertEqual(rows[0]["percent"], 1.0)
        self.assertNotIn("\n", rows[0]["resetsAt"])

    def test_empty_or_broken_payload_yields_nothing(self):
        for bad in ({}, {"usage": None}, {"usage": {"weekly": {"percent": "nan"}}}, "not a dict"):
            self.assertEqual(self.parse(bad, now=NOW), [])


class OpenCodeCredentialAndUrlTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.home = self.root / "home"
        self.state = self.root / "state"
        self.home.mkdir()
        self.state.mkdir()
        self.ns = load_opencode(self.home, self.state)
        self._old_env = os.environ.pop("OPENCODE_GO_API_KEY", None)
        self.addCleanup(self._restore_env)

    def _restore_env(self):
        if self._old_env is None:
            os.environ.pop("OPENCODE_GO_API_KEY", None)
        else:
            os.environ["OPENCODE_GO_API_KEY"] = self._old_env

    def test_lookup_order_env_then_dotenv_then_auth_json(self):
        auth = self.home / ".local" / "share" / "opencode" / "auth.json"
        auth.parent.mkdir(parents=True)
        auth.write_text(json.dumps({"opencode-go": {"type": "api", "key": "from-auth-json"}}))
        self.assertEqual(self.ns["opencode_api_key"](), "from-auth-json")

        (self.home / ".env").write_text('export OPENCODE_GO_API_KEY="from-dotenv"\n')
        self.assertEqual(self.ns["opencode_api_key"](), "from-dotenv")

        os.environ["OPENCODE_GO_API_KEY"] = "from-env"
        self.assertEqual(self.ns["opencode_api_key"](), "from-env")

    def test_rejects_symlink_fifo_oversized_and_control_chars(self):
        real = self.root / "real-auth.json"
        real.write_text(json.dumps({"opencode-go": {"key": "via-symlink"}}))
        auth = self.home / ".local" / "share" / "opencode" / "auth.json"
        auth.parent.mkdir(parents=True)
        auth.symlink_to(real)
        self.assertEqual(self.ns["opencode_api_key"](), "", "symlink auth.json must be refused")

        auth.unlink()
        os.mkfifo(auth)
        self.assertEqual(self.ns["opencode_api_key"](), "", "FIFO auth.json must not block or return data")

        auth.unlink()
        auth.write_text(" " * (self.ns["OPENCODE_KEY_FILE_MAX"] + 100))
        self.assertEqual(self.ns["opencode_api_key"](), "", "oversized auth.json must be refused")

        os.environ["OPENCODE_GO_API_KEY"] = "bad\r\nX-Injected: yes"
        self.assertEqual(self.ns["opencode_api_key"](), "", "control chars in API key must be rejected")

    def test_url_allowlist_and_redirect_handler(self):
        allowed = self.ns["_opencode_url_allowed"]
        self.assertTrue(allowed("https://opencode.ai/inference/go/v1/usage"))
        self.assertTrue(allowed("https://opencode.ai:443/inference/go/v1/usage"))
        for bad in (
            "http://opencode.ai/inference/go/v1/usage",
            "https://evil.example/inference/go/v1/usage",
            "https://opencode.ai.evil.example/inference/go/v1/usage",
            "https://user@opencode.ai/inference/go/v1/usage",
            "https://opencode.ai:8443/inference/go/v1/usage",
            "file:///etc/passwd",
        ):
            self.assertFalse(allowed(bad), f"must reject {bad}")

        handler = self.ns["_OpenCodeRedirectHandler"]()
        req = urllib.request.Request("https://opencode.ai/inference/go/v1/usage")
        with self.assertRaises(urllib.error.URLError):
            handler.redirect_request(req, None, 302, "Found", {}, "https://evil.example/steal")
        with self.assertRaises(urllib.error.URLError):
            handler.redirect_request(req, None, 302, "Found", {}, "http://opencode.ai/downgrade")


class OpenCodeBackoffAndSecretsTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.home = self.root / "home"
        self.state = self.root / "state"
        self.home.mkdir()
        self.state.mkdir()
        self.fake = FakeOpenCodeNet()
        self.ns = load_opencode(self.home, self.state, fake=self.fake, now=NOW)
        self._old_env = os.environ.pop("OPENCODE_GO_API_KEY", None)
        self.addCleanup(self._restore_env)
        auth = self.home / ".local" / "share" / "opencode" / "auth.json"
        auth.parent.mkdir(parents=True)
        self.sentinel = "sk-opencode-sentinel-SECRET-987654321"
        auth.write_text(json.dumps({"opencode-go": {"key": self.sentinel}}))

    def _restore_env(self):
        if self._old_env is None:
            os.environ.pop("OPENCODE_GO_API_KEY", None)
        else:
            os.environ["OPENCODE_GO_API_KEY"] = self._old_env

    def _valid_body(self):
        return json.dumps({
            "usage": {
                "rolling": {"status": "ok", "percent": 20, "resetsAt": iso_at(NOW + 2 * 3600_000)},
                "weekly": {"status": "ok", "percent": 40, "resetsAt": iso_at(NOW + 3 * 86400_000)},
                "monthly": {"status": "ok", "percent": 25, "resetsAt": iso_at(NOW + 15 * 86400_000)},
            }
        }).encode()

    def test_caches_on_success_and_honors_ttl(self):
        self.fake.body = self._valid_body()
        self.ns["refresh_opencode_usage"]()
        self.assertEqual(len(self.fake.calls), 1)
        self.assertTrue(self.ns["opencode_configured"]())
        self.assertFalse((self.state / "opencode-usage.tried").exists())

        # Within TTL: no second call
        self.ns["now_ms"] = NOW + 60_000
        self.ns["refresh_opencode_usage"]()
        self.assertEqual(len(self.fake.calls), 1)

        # Past TTL: refreshes cleanly
        self.ns["now_ms"] = NOW + self.ns["OPENCODE_USAGE_TTL_MS"] + 1000
        self.ns["refresh_opencode_usage"]()
        self.assertEqual(len(self.fake.calls), 2)

    def test_http_401_backs_off_one_hour_and_surfaces_status(self):
        self.fake.error = urllib.error.HTTPError(
            "https://opencode.ai/inference/go/v1/usage", 401, "Unauthorized", {}, io.BytesIO(b"{}")
        )
        self.ns["refresh_opencode_usage"]()
        self.assertFalse(self.ns["opencode_configured"](), "no cached quota means lane stays hidden")
        # 30 minutes later: still backed off
        self.ns["now_ms"] = NOW + 30 * 60_000
        self.ns["refresh_opencode_usage"]()
        self.assertEqual(len(self.fake.calls), 1)
        payload = self.ns["with_opencode_limits"]({})
        self.assertIn("401", payload["limitsStatus"])
        # Past 1 hour: retries
        self.ns["now_ms"] = NOW + self.ns["OPENCODE_AUTH_RETRY_MS"] + 1000
        self.fake.error = None
        self.fake.body = self._valid_body()
        self.ns["refresh_opencode_usage"]()
        self.assertEqual(len(self.fake.calls), 2)
        self.assertEqual(self.ns["with_opencode_limits"]({})["limitsStatus"], "")

    def test_http_403_entitlement_backs_off_six_hours_and_never_echoes_raw_text(self):
        body = json.dumps({
            "type": "error",
            "error": {"type": "EntitlementError", "message": "OpenCode Go subscription required."},
        }).encode()
        self.fake.error = urllib.error.HTTPError(
            "https://opencode.ai/inference/go/v1/usage", 403, "Forbidden", {}, io.BytesIO(body)
        )
        self.ns["refresh_opencode_usage"]()
        self.assertFalse(self.ns["opencode_configured"]())
        # 5 hours later: still backed off
        self.ns["now_ms"] = NOW + 5 * 3600_000
        self.ns["refresh_opencode_usage"]()
        self.assertEqual(len(self.fake.calls), 1)
        payload = self.ns["with_opencode_limits"]({})
        self.assertEqual(payload["limitsStatus"], "OpenCode Go subscription required")
        # Past 6 hours: retries
        self.ns["now_ms"] = NOW + self.ns["OPENCODE_ENTITLEMENT_RETRY_MS"] + 1000
        self.fake.error = None
        self.fake.body = self._valid_body()
        self.ns["refresh_opencode_usage"]()
        self.assertEqual(len(self.fake.calls), 2)

    def test_editing_credential_file_clears_backoff_immediately(self):
        self.fake.error = urllib.error.HTTPError(
            "https://opencode.ai/inference/go/v1/usage", 403, "Forbidden", {}, io.BytesIO(b"{}")
        )
        self.ns["refresh_opencode_usage"]()
        self.assertEqual(len(self.fake.calls), 1)
        # Touch auth.json with a newer mtime -> retries right away
        auth = self.home / ".local" / "share" / "opencode" / "auth.json"
        st = auth.stat()
        os.utime(auth, ns=(st.st_atime_ns, st.st_mtime_ns + 1_000_000_000))
        self.fake.error = None
        self.fake.body = self._valid_body()
        self.ns["now_ms"] = NOW + 5000
        self.ns["refresh_opencode_usage"]()
        self.assertEqual(len(self.fake.calls), 2)

    def test_transient_error_keeps_old_cache_and_does_not_leak_secret(self):
        old = {"limits": [{"label": "Weekly (7-day)", "percent": 0.42, "resetsAt": ""}], "measuredAt": NOW - 600_000}
        (self.state / "opencode-usage.json").write_text(json.dumps(old))
        self.fake.error = urllib.error.URLError("offline")
        self.ns["refresh_opencode_usage"]()
        self.assertEqual(json.loads((self.state / "opencode-usage.json").read_text()), old)

        # Sentinel key must never appear in any state file
        for p in self.state.rglob("*"):
            if p.is_file():
                self.assertNotIn(self.sentinel, p.read_text(errors="replace"), f"secret leaked into {p.name}")

    def test_oversized_response_is_rejected(self):
        self.fake.body = b"{" + b" " * (self.ns["OPENCODE_RESPONSE_MAX"] + 16) + b"}"
        self.ns["refresh_opencode_usage"]()
        self.assertFalse((self.state / "opencode-usage.json").exists())

    def test_end_to_end_collector_keeps_opencode_secret_out_of_outputs(self):
        """Run the real bin/burnbar-collect script with a cached opencode-usage.json
        and an auth.json sentinel key, proving presence, weekly pace, and zero leakage."""
        out_dir = self.state / "omarchy" / "burnbar"
        out_dir.mkdir(parents=True)
        now_ms = int(__import__("time").time() * 1000)
        cached = {
            "limits": [
                {"label": "Session (5-hour)", "percent": 0.15, "resetsAt": iso_at(now_ms + 3 * 3600_000)},
                {"label": "Weekly (7-day)", "percent": 0.35, "resetsAt": iso_at(now_ms + 4 * 86400_000)},
                {"label": "Monthly", "percent": 0.20, "resetsAt": iso_at(now_ms + 15 * 86400_000)},
            ],
            "measuredAt": now_ms,
        }
        (out_dir / "opencode-usage.json").write_text(json.dumps(cached))
        env = {
            "HOME": str(self.home),
            "XDG_STATE_HOME": str(self.state),
            "XDG_CACHE_HOME": str(self.root / "cache"),
            "XDG_DATA_HOME": str(self.home / ".local" / "share"),
            "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
        }
        res = subprocess.run(
            [sys.executable, str(COLLECT), "--no-local", "--print"],
            env=env, capture_output=True, text=True, timeout=15,
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertNotIn(self.sentinel, res.stdout)
        self.assertNotIn(self.sentinel, res.stderr)
        payload = json.loads(res.stdout)
        self.assertTrue(payload["presence"]["opencode"])
        oc = payload["opencode"]
        self.assertEqual([r["label"] for r in oc["limits"]], ["Session (5-hour)", "Weekly (7-day)", "Monthly"])
        self.assertEqual(oc["limitsLive"], True)
        self.assertGreater(oc["limits"][1]["pace"]["windowMs"], 0)
        self.assertIn("opencode", payload["buckets"][0])
        for p in out_dir.rglob("*"):
            if p.is_file():
                self.assertNotIn(self.sentinel, p.read_text(errors="replace"), f"secret leaked into {p.name}")

    def test_end_to_end_suppressed_idle_rolling_reset_leaves_pace_empty(self):
        """A suppressed idle 5-hour resetsAt ('') produces windowMs == 0 in with_pace
        while weekly and monthly pace still populate cleanly."""
        out_dir = self.state / "omarchy" / "burnbar"
        out_dir.mkdir(parents=True)
        now_ms = int(__import__("time").time() * 1000)
        cached = {
            "limits": [
                {"label": "Session (5-hour)", "percent": 0.0, "resetsAt": ""},
                {"label": "Weekly (7-day)", "percent": 0.12, "resetsAt": iso_at(now_ms + 5 * 86400_000)},
                {"label": "Monthly", "percent": 0.06, "resetsAt": iso_at(now_ms + 20 * 86400_000)},
            ],
            "measuredAt": now_ms,
        }
        (out_dir / "opencode-usage.json").write_text(json.dumps(cached))
        env = {
            "HOME": str(self.home),
            "XDG_STATE_HOME": str(self.state),
            "XDG_CACHE_HOME": str(self.root / "cache"),
            "XDG_DATA_HOME": str(self.home / ".local" / "share"),
            "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
        }
        res = subprocess.run(
            [sys.executable, str(COLLECT), "--no-local", "--print"],
            env=env, capture_output=True, text=True, timeout=15,
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        oc = json.loads(res.stdout)["opencode"]
        self.assertEqual(oc["limits"][0]["resetsAt"], "")
        self.assertEqual(oc["limits"][0]["pace"]["windowMs"], 0)
        self.assertEqual(oc["limits"][0]["pace"]["resetsMs"], 0)
        self.assertGreater(oc["limits"][1]["pace"]["windowMs"], 0)
        self.assertGreater(oc["limits"][2]["pace"]["windowMs"], 0)


if __name__ == "__main__":
    unittest.main()

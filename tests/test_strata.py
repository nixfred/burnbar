"""Unit and mock-HTTP integration tests for local Strata support:
status probe, auto-detection tie-breaker, auth/redirect/URL hardening,
process CPU matching, model control, and native collector token metering.

All HTTP tests bind ephemeral 127.0.0.1:0 mock servers; nothing ever touches
a live Strata server on port 8080.
"""

import json
import os
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from unittest import mock

from test_local_scripts import ROOT, load_script


class MockServer:
    def __init__(self, handler_fn):
        self.handler_fn = handler_fn
        self.requests = []
        outer = self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, fmt, *args):
                pass

            def _dispatch(self, method):
                length = int(self.headers.get("Content-Length") or "0")
                body = self.rfile.read(length) if length > 0 else b""
                outer.requests.append({
                    "method": method,
                    "path": self.path,
                    "headers": {k.lower(): v for k, v in self.headers.items()},
                    "body": body,
                })
                status, payload, extra_headers = outer.handler_fn(method, self.path, self.headers, body)
                self.send_response(status)
                for hk, hv in (extra_headers or {}).items():
                    self.send_header(hk, hv)
                if isinstance(payload, bytes):
                    raw = payload
                elif payload is None:
                    raw = b""
                else:
                    raw = json.dumps(payload).encode("utf-8")
                    self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(raw)))
                self.end_headers()
                if raw:
                    self.wfile.write(raw)

            def do_GET(self):
                self._dispatch("GET")

            def do_POST(self):
                self._dispatch("POST")

        self.httpd = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.port = self.httpd.server_address[1]
        self.url = f"http://127.0.0.1:{self.port}"
        self.thread = threading.Thread(target=self.httpd.serve_forever, daemon=True)
        self.thread.start()

    def close(self):
        self.httpd.shutdown()
        self.httpd.server_close()

    def __enter__(self):
        return self

    def __exit__(self, *_args):
        self.close()


def make_strata_handler(state):
    """Build a mock Strata HTTP handler matching Niko1221/Strata server.py."""
    def handle(method, path, headers, body):
        api_key = state.get("api_key", "")
        telem_key = state.get("telemetry_key", "")
        auth = headers.get("Authorization", "")
        given = auth[7:].strip() if auth.lower().startswith("bearer ") else headers.get("x-api-key", "")

        def auth_ok():
            return not api_key or given == api_key

        def telem_ok():
            return (not api_key and not telem_key) or (api_key and given == api_key) or (telem_key and given == telem_key)

        if path == "/health":
            return 200, {
                "status": "ok",
                "service": state.get("service", "strata"),
                "model": state.get("model", "demo-model"),
                "family": state.get("family", "demo-family"),
                "max_context": state.get("context", 131072),
                "loaded": state.get("loaded", True),
                "images": False,
                "api_key": bool(api_key),
                "image_generation": False,
            }, {}

        if path == "/v1/status":
            if not auth_ok():
                return 401, {"error": {"type": "authentication_error", "message": "missing or wrong API key"}}, {}
            if state.get("status_mode") == "fail500":
                return 500, {"error": {"message": "status unavailable"}}, {}
            payload = {
                "service": "strata",
                "model": state.get("model", "demo-model"),
                "loaded": state.get("loaded", True),
                "auto_load": True,
                "engine": state.get("engine", "0.0-test"),
                "started": state.get("started", 1789000000),
                "cache_max_tokens": state.get("context", 131072),
                "context": {"native": state.get("context", 131072), "max_positions": state.get("context", 131072)},
                "activity": {
                    "requests": len(state.get("requests", [])),
                    "in_flight": state.get("in_flight", 0),
                    "last_request_at": 1789000100,
                },
            }
            if state.get("status_mode") == "no_activity":
                del payload["activity"]
            return 200, payload, {}

        if path == "/v1/telemetry":
            if not telem_ok():
                return 401, {"error": {"type": "authentication_error", "message": "missing or wrong telemetry key"}}, {}
            return 200, {
                "schema_version": 1,
                "source": "server-v1",
                "instance": {"boot_time": state.get("started", 1789000000), "server": "strata"},
                "model": {"id": state.get("model", "demo-model"), "loaded": state.get("loaded", True), "context": state.get("context", 131072)},
                "work": {"active": state.get("in_flight", 0), "queued": 0},
                # Match real Strata server.py: /v1/telemetry slices svc.metrics() which returns last 12 requests.
                "recent": list(state.get("requests", []))[-12:][::-1],
            }, {}

        if path == "/metrics?requests=all":
            if not auth_ok():
                return 401, {"error": {"type": "authentication_error", "message": "missing or wrong API key"}}, {}
            return 200, {
                "instance_id": state.get("instance_id", "inst-1"),
                "engine": {"model": state.get("model", "demo-model")},
                "requests": list(state.get("requests", [])),
                "totals": {"since": state.get("started", 1789000000), "requests": len(state.get("requests", []))},
            }, {}

        if method == "POST" and path == "/load":
            if not auth_ok():
                return 401, {"error": {"message": "unauthorized"}}, {}
            if not headers.get("Content-Type", "").startswith("application/json"):
                return 415, {"error": {"message": "send application/json"}}, {}
            if state.get("load_status", 200) != 200:
                return state["load_status"], {"error": {"message": state.get("load_error", "GPU busy")}}, {}
            state["loaded"] = True
            return 200, {"status": "loaded"}, {}

        if method == "POST" and path == "/unload":
            if not auth_ok():
                return 401, {"error": {"message": "unauthorized"}}, {}
            if not headers.get("Content-Type", "").startswith("application/json"):
                return 415, {"error": {"message": "send application/json"}}, {}
            if state.get("in_flight", 0) > 0:
                return 409, {"status": "busy"}, {}
            state["loaded"] = False
            return 200, {"status": "unloaded"}, {}

        return 404, {"error": {"message": "not found"}}, {}

    return handle


def make_ollama_handler(models):
    def handle(method, path, headers, body):
        if path == "/api/ps":
            return 200, {"models": models}, {}
        if path == "/api/version":
            return 200, {"version": "0.15.1"}, {}
        return 404, {"error": "not found"}, {}
    return handle


class StrataStatusTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.status = load_script(ROOT / "bin" / "burnbar-local-status", "strata_test_status")
        cls.control = load_script(ROOT / "bin" / "burnbar-local-control", "strata_test_control")

    def test_embedded_credentials_in_url_are_rejected(self):
        for mod in (self.status, self.control):
            with self.assertRaises(ValueError):
                mod.normalize_url("http://user:pass@127.0.0.1:8080")

    def test_http_redirects_are_refused(self):
        def redirect_handler(method, path, headers, body):
            return 302, None, {"Location": "http://127.0.0.1:9999/steal"}

        with MockServer(redirect_handler) as srv:
            with self.assertRaises(self.status.urllib.error.HTTPError):
                self.status.strata_get_json(srv.url, "/health")
            with self.assertRaises(self.status.urllib.error.HTTPError):
                self.status.ollama_models(srv.url)
            code, _ = self.control.strata_request(srv.url, "/health")
            self.assertEqual(code, 302)
            with self.assertRaises(self.control.urllib.error.HTTPError):
                self.control.request(srv.url, "/api/ps")

    def test_environment_proxies_are_never_used_for_local_requests(self):
        def proxy_handler(method, path, headers, body):
            return 502, {"error": "proxy must not be used"}, {}

        state = {"loaded": True, "model": "demo-model"}
        proxies = {
            "http_proxy": "",
            "HTTP_PROXY": "",
            "no_proxy": "",
            "NO_PROXY": "",
        }
        with MockServer(proxy_handler) as proxy, MockServer(make_strata_handler(state)) as srv:
            proxies["http_proxy"] = proxies["HTTP_PROXY"] = proxy.url
            with mock.patch.dict(os.environ, proxies, clear=False):
                self.assertEqual(self.status.strata_health(srv.url)["service"], "strata")
                code, _ = self.control.strata_request(srv.url, "/health")
                self.assertEqual(code, 200)
            self.assertEqual(proxy.requests, [])

    def test_non_loopback_strata_url_is_rejected_everywhere(self):
        for bad_url in ("http://192.168.1.50:8080", "http://evil.example:8080"):
            with self.assertRaises(ValueError):
                self.status.strata_get_json(bad_url, "/health")
            with self.assertRaises(ValueError):
                self.control.strata_request(bad_url, "/health")
            res = self.status.resolve_runtime("strata", "http://127.0.0.1:11434", bad_url, "localhost")
            self.assertFalse(res["ok"])
            self.assertIn("localhost", res["error"])

    def test_strata_unauthenticated_never_infers_active_from_gpu_load(self):
        import io
        state = {"api_key": "full-secret", "loaded": True, "in_flight": 0, "model": "demo-model"}
        with MockServer(make_strata_handler(state)) as srv:
            with mock.patch.object(self.status, "discover_gpu",
                                   return_value={"hasGpu": True, "gpuName": "AMD", "backend": "amd",
                                                 "where": "local", "reason": ""}), \
                 mock.patch.object(self.status, "telemetry",
                                   return_value=({"gpu": 100.0, "cpu": 3.0, "gpuName": "AMD"}, "")), \
                 mock.patch.object(self.status, "strata_secret", return_value=""), \
                 mock.patch.object(sys, "argv", ["burnbar-local-status", "--runtime", "strata",
                                                 "--strata-url", srv.url, "--host", "localhost"]), \
                 mock.patch("sys.stdout", new_callable=io.StringIO) as out:
                rc = self.status.main()
        self.assertEqual(rc, 0)
        data = json.loads(out.getvalue())
        self.assertTrue(data["online"])
        self.assertFalse(data["active"])
        self.assertEqual(data["load"], 3.0)
        self.assertEqual(data["gpu"], 100.0)
        self.assertEqual(data["telemetryError"], "")
        self.assertIn("STRATA_API_KEY", data["authError"])

    def test_strata_discovers_key_from_standard_local_launch_config(self):
        with tempfile.TemporaryDirectory() as tmp:
            st_dir = Path(tmp) / "state" / "strata"
            launch_dir = st_dir / "launch"
            launch_dir.mkdir(parents=True)
            cfg_dir = Path(tmp) / "config" / "strata" / "launch-presets"
            cfg_dir.mkdir(parents=True)
            (st_dir / "last-run-launch-demo.json").write_text(json.dumps({
                "pid": os.getpid(), "profile": "launch-demo", "started": 1790000000.0,
            }))
            (launch_dir / "demo.json").write_text(json.dumps({
                "port": 8080, "model_name": "demo-model", "api_key": "cfg-secret-123",
            }))
            key = self.status.strata_config_secret(
                "http://127.0.0.1:8080", model_name="demo-model",
                state_dir=st_dir, config_dir=cfg_dir.parent,
            )
            self.assertEqual(key, "cfg-secret-123")
            # Non-loopback URL must never receive a local Strata config key.
            self.assertEqual(
                self.status.strata_config_secret(
                    "http://192.168.1.99:8080", model_name="demo-model",
                    state_dir=st_dir, config_dir=cfg_dir.parent,
                ),
                "",
            )
            # Symlink launch file must be refused (O_NOFOLLOW).
            real_cfg = Path(tmp) / "real.json"
            real_cfg.write_text(json.dumps({"port": 8081, "api_key": "symlink-secret"}))
            (launch_dir / "sym.json").symlink_to(real_cfg)
            self.assertEqual(
                self.status.strata_config_secret(
                    "http://127.0.0.1:8081", state_dir=st_dir, config_dir=cfg_dir.parent,
                ),
                "",
            )

    def test_discovery_requires_live_pid_and_port_or_model_match(self):
        proc = subprocess.Popen([sys.executable, "-c", "pass"])
        dead_pid = proc.pid
        proc.wait()
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            st_dir = root / "state" / "strata"
            launch_dir = st_dir / "launch"
            launch_dir.mkdir(parents=True)
            cfg_root = root / "config" / "strata"
            preset_dir = cfg_root / "launch-presets"
            preset_dir.mkdir(parents=True)
            # Dead last-run record (newest) whose launch config has neither a
            # port nor the running model: neither step may supply its key.
            (st_dir / "last-run-launch-dead.json").write_text(json.dumps({
                "pid": dead_pid, "profile": "launch-dead", "started": 1999999999.0,
            }))
            (launch_dir / "dead.json").write_text(json.dumps({
                "model_name": "other-model", "api_key": "dead-secret",
            }))
            (preset_dir / "score0.json").write_text(json.dumps({
                "model_name": "other-model", "api_key": "score0-secret",
            }))
            url = "http://127.0.0.1:8080"
            self.assertEqual(
                self.status.strata_config_secret(url, model_name="demo-model", state_dir=st_dir, config_dir=cfg_root), "")
            self.assertEqual(
                self.control.strata_config_api_key(url, model_name_hint="demo-model", state_dir=st_dir, config_dir=cfg_root), "")
            # Port match alone is eligible.
            (preset_dir / "portonly.json").write_text(json.dumps({
                "port": 8080, "model_name": "other-model", "api_key": "port-secret",
            }))
            self.assertEqual(
                self.status.strata_config_secret(url, model_name="demo-model", state_dir=st_dir, config_dir=cfg_root),
                "port-secret")
            (preset_dir / "portonly.json").unlink()
            # Model match alone is eligible.
            (preset_dir / "modelonly.json").write_text(json.dumps({
                "model_name": "demo-model", "api_key": "model-secret",
            }))
            self.assertEqual(
                self.control.strata_config_api_key(url, model_name_hint="demo-model", state_dir=st_dir, config_dir=cfg_root),
                "model-secret")

    def test_non_strata_service_is_rejected_and_never_receives_api_key(self):
        state = {"service": "not-strata", "api_key": "super-secret-token"}
        with MockServer(make_strata_handler(state)) as srv:
            with mock.patch.dict(os.environ, {"STRATA_API_KEY": "super-secret-token"}, clear=False):
                with self.assertRaises(ValueError):
                    self.status.strata_probe(srv.url)
        self.assertEqual(len(srv.requests), 1)
        self.assertEqual(srv.requests[0]["path"], "/health")
        self.assertNotIn("authorization", srv.requests[0]["headers"])

    def test_strata_probe_loaded_idle_and_inferencing(self):
        state = {"loaded": True, "in_flight": 0, "model": "demo-model", "engine": "0.0-test", "context": 65536}
        with MockServer(make_strata_handler(state)) as srv:
            got = self.status.strata_probe(srv.url)
            self.assertEqual(got["runtime"], "strata")
            self.assertEqual(got["version"], "0.0-test")
            self.assertEqual(got["configuredModel"], "demo-model")
            self.assertEqual(len(got["models"]), 1)
            self.assertEqual(got["models"][0]["contextLength"], 65536)
            self.assertEqual(got["models"][0]["state"], "loaded")
            self.assertFalse(got["active"])
            self.assertTrue(got["capabilities"]["authoritativeActive"])
            self.assertFalse(got["capabilities"]["catalog"])
            self.assertFalse(got["capabilities"]["eviction"])
            self.assertFalse(got["capabilities"]["modelVram"])

            state["in_flight"] = 1
            got_busy = self.status.strata_probe(srv.url)
            self.assertTrue(got_busy["active"])
            self.assertEqual(got_busy["models"][0]["state"], "inferencing")

            state["in_flight"] = 0
            state["loaded"] = False
            got_unloaded = self.status.strata_probe(srv.url)
            self.assertEqual(got_unloaded["models"], [])
            self.assertEqual(got_unloaded["configuredModel"], "demo-model")
            self.assertFalse(got_unloaded["active"])

    def test_strata_probe_telemetry_key_fallback_and_auth_error(self):
        state = {"api_key": "full-secret", "telemetry_key": "ro-telem-secret", "loaded": True, "in_flight": 1}
        with MockServer(make_strata_handler(state)) as srv:
            with mock.patch.dict(os.environ, {"STRATA_API_KEY": "", "STRATA_TELEMETRY_KEY": "ro-telem-secret"}, clear=False):
                got = self.status.strata_probe(srv.url)
            self.assertTrue(got["active"])
            self.assertTrue(got["capabilities"]["authoritativeActive"])
            self.assertEqual(got["authError"], "")

            with mock.patch.dict(os.environ, {"STRATA_API_KEY": "", "STRATA_TELEMETRY_KEY": ""}, clear=False):
                with mock.patch.object(self.status, "strata_secret", return_value=""):
                    got_no_key = self.status.strata_probe(srv.url)
            self.assertIn("STRATA_API_KEY", got_no_key["authError"])
            self.assertNotIn("full-secret", got_no_key["authError"])
            self.assertFalse(got_no_key["capabilities"]["authoritativeActive"])
            # /health still revealed the loaded model.
            self.assertEqual(len(got_no_key["models"]), 1)

    def test_keyless_status_failure_or_missing_activity_falls_back_to_telemetry(self):
        for mode in ("fail500", "no_activity"):
            with self.subTest(mode=mode):
                state = {"loaded": True, "in_flight": 1, "status_mode": mode}
                with MockServer(make_strata_handler(state)) as srv:
                    with mock.patch.dict(os.environ, {"STRATA_API_KEY": "", "STRATA_TELEMETRY_KEY": ""}, clear=False):
                        got = self.status.strata_probe(srv.url)
                paths = [r["path"] for r in srv.requests]
                self.assertIn("/v1/telemetry", paths)
                self.assertTrue(got["capabilities"]["authoritativeActive"])
                self.assertTrue(got["active"])
                self.assertEqual(got["authError"], "")

    def test_rejected_api_key_falls_back_to_telemetry_key(self):
        state = {"api_key": "right-key", "telemetry_key": "ro-telem-secret", "loaded": True, "in_flight": 1}

        def fake_secret(var_name, **kw):
            return "ro-telem-secret" if var_name == "STRATA_TELEMETRY_KEY" else "wrong-key"

        with MockServer(make_strata_handler(state)) as srv:
            with mock.patch.object(self.status, "strata_secret", side_effect=fake_secret):
                got = self.status.strata_probe(srv.url)
            paths = [r["path"] for r in srv.requests]
            auths = [r["headers"].get("authorization") for r in srv.requests]
        self.assertTrue(got["active"])
        self.assertTrue(got["capabilities"]["authoritativeActive"])
        self.assertIn("/v1/telemetry", paths)
        self.assertEqual(auths[paths.index("/v1/telemetry")], "Bearer ro-telem-secret")

    def test_explicit_telemetry_key_stays_read_only_and_skips_full_key_discovery(self):
        state = {"api_key": "full-secret", "telemetry_key": "ro-telem-secret", "loaded": True, "in_flight": 1}
        with MockServer(make_strata_handler(state)) as srv:
            with mock.patch.dict(os.environ, {"STRATA_API_KEY": "", "STRATA_TELEMETRY_KEY": "ro-telem-secret"}, clear=False), \
                 mock.patch.object(self.status, "strata_config_secret", return_value="full-secret") as discover:
                got = self.status.strata_probe(srv.url)
            paths = [r["path"] for r in srv.requests]
            auths = [r["headers"].get("authorization") for r in srv.requests]
        self.assertTrue(got["active"])
        self.assertTrue(got["capabilities"]["authoritativeActive"])
        self.assertIn("/v1/telemetry", paths)
        self.assertNotIn("/v1/status", paths)
        self.assertEqual(auths[paths.index("/v1/telemetry")], "Bearer ro-telem-secret")
        discover.assert_not_called()

    def test_auto_tie_breaker_idle_ollama_vs_loaded_strata_and_conflict(self):
        strata_state = {"loaded": True, "in_flight": 0, "model": "Strata-Model"}
        ollama_models = []
        with MockServer(make_ollama_handler(ollama_models)) as ollama_srv, \
             MockServer(make_strata_handler(strata_state)) as strata_srv:
            # Idle Ollama + loaded Strata -> picks Strata
            res = self.status.resolve_runtime("auto", ollama_srv.url, strata_srv.url, "localhost")
            self.assertTrue(res["ok"])
            self.assertEqual(res["runtime"], "strata")

            # Both idle -> picks Ollama (backwards-compatible)
            strata_state["loaded"] = False
            res_idle = self.status.resolve_runtime("auto", ollama_srv.url, strata_srv.url, "localhost")
            self.assertTrue(res_idle["ok"])
            self.assertEqual(res_idle["runtime"], "ollama")

            # Both loaded -> explicit ambiguous conflict
            strata_state["loaded"] = True
            ollama_models.append({"name": "llama3.2:3b", "size": 2_000_000_000, "size_vram": 2_000_000_000})
            res_both = self.status.resolve_runtime("auto", ollama_srv.url, strata_srv.url, "localhost")
            self.assertFalse(res_both["ok"])
            self.assertEqual(res_both["runtime"], "ambiguous")
            self.assertIn("localRuntime", res_both["error"])

    def test_remote_host_refuses_explicit_strata_for_now(self):
        import io
        res = self.status.resolve_runtime("strata", "http://127.0.0.1:11434", "http://127.0.0.1:8080", "nano")
        self.assertFalse(res["ok"])
        self.assertIn("localhost", res["error"])
        # main() with --runtime strata on a remote host must refuse BEFORE
        # discover_gpu() so a Strata pre-probe never opens an ssh session.
        with mock.patch.object(self.status, "discover_gpu", side_effect=AssertionError("discover_gpu must not run")), \
             mock.patch.object(sys, "argv", ["burnbar-local-status", "--runtime", "strata", "--host", "nano"]), \
             mock.patch("sys.stdout", new_callable=io.StringIO) as out:
            rc = self.status.main()
        self.assertEqual(rc, 0)
        data = json.loads(out.getvalue())
        self.assertFalse(data["online"])
        self.assertTrue(data["remote"])
        self.assertIn("localhost", data["error"])

    def test_discovery_rejects_conflicting_explicit_port_even_on_model_match(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            st_dir = root / "state" / "strata"
            cfg_root = root / "config" / "strata"
            preset_dir = cfg_root / "launch-presets"
            preset_dir.mkdir(parents=True)
            (preset_dir / "other-port.json").write_text(json.dumps({
                "port": 9090, "model_name": "demo-model", "api_key": "wrong-port-secret",
            }))
            url = "http://127.0.0.1:8080"
            self.assertEqual(
                self.status.strata_config_secret(url, model_name="demo-model", state_dir=st_dir, config_dir=cfg_root),
                "",
            )
            self.assertEqual(
                self.control.strata_config_api_key(url, model_name_hint="demo-model", state_dir=st_dir, config_dir=cfg_root),
                "",
            )

    def test_long_model_id_up_to_256_chars_is_not_truncated_by_status(self):
        long_model = "models/" + "a" * 160 + ".gguf"
        state = {"loaded": True, "in_flight": 0, "model": long_model}
        with MockServer(make_strata_handler(state)) as srv:
            got = self.status.strata_probe(srv.url)
        self.assertEqual(got["configuredModel"], long_model)
        self.assertEqual(got["models"][0]["name"], long_model)

    def test_strata_process_cpu_ticks_and_symlink_secret_refusal(self):
        with tempfile.TemporaryDirectory() as tmp:
            proc = Path(tmp) / "proc"
            proc.mkdir()
            for pid, comm, u, s in [
                (10, b"strata\n", 20, 5),
                (11, b"strata-q4-lite\n", 10, 5),
                (12, b"ollama\n", 999, 999),
                (13, b"weird\xff\xfe\n", 888, 888),
            ]:
                d = proc / str(pid)
                d.mkdir()
                (d / "comm").write_bytes(comm)
                (d / "stat").write_bytes(
                    b"%d (x) S 1 1 1 0 -1 0 0 0 0 0 %d %d 0 0 20 0 1 0 100 0 0\n" % (pid, u, s)
                )
            self.assertEqual(self.status.runner_ticks("strata", str(proc)), 40)
            self.assertEqual(self.status.ollama_ticks(str(proc)), 1998)

            # Symlink ~/.env must be refused (O_NOFOLLOW).
            real_env = Path(tmp) / "real.env"
            real_env.write_text("STRATA_API_KEY=secret123\n")
            link_env = Path(tmp) / "link.env"
            link_env.symlink_to(real_env)
            with mock.patch.dict(os.environ, {"STRATA_API_KEY": ""}, clear=False):
                self.assertEqual(self.status.strata_secret("STRATA_API_KEY", env_path=link_env), "")
                self.assertEqual(self.status.strata_secret("STRATA_API_KEY", env_path=real_env), "secret123")

        # Parameterized Tegra snippet remains valid POSIX sh.
        snippet = self.status._tegra_snippet_for_runtime("strata")
        chk = subprocess.run(["sh", "-n"], input=snippet, capture_output=True, text=True)
        self.assertEqual(chk.returncode, 0, chk.stderr)


class StrataControlTests(unittest.TestCase):
    def _run_control(self, args, env_extra=None):
        env = dict(os.environ)
        env.pop("STRATA_API_KEY", None)
        if env_extra:
            env.update(env_extra)
        return subprocess.run(
            [sys.executable, str(ROOT / "bin" / "burnbar-local-control"), *args],
            capture_output=True, text=True, env=env, timeout=15,
        )

    def test_strata_control_list_load_unload_busy_and_error_paths(self):
        state = {"api_key": "ctrl-secret", "loaded": False, "in_flight": 0, "model": "demo-model"}
        with MockServer(make_strata_handler(state)) as srv:
            # list succeeds via /health
            r_list = self._run_control(["--runtime", "strata", "--strata-url", srv.url, "list"])
            self.assertEqual(r_list.returncode, 0, r_list.stdout)
            data = json.loads(r_list.stdout)
            self.assertTrue(data["ok"])
            self.assertEqual(data["runtime"], "strata")
            self.assertFalse(data["capabilities"]["catalog"])
            self.assertEqual(data["models"][0]["name"], "demo-model")
            self.assertFalse(data["models"][0]["loaded"])

            # load without key fails cleanly without leaking anything
            r_nokey = self._run_control(["--runtime", "strata", "--strata-url", srv.url, "--", "load", "demo-model"])
            self.assertEqual(r_nokey.returncode, 1)
            self.assertIn("STRATA_API_KEY", json.loads(r_nokey.stdout)["error"])

            # load with key succeeds and sends application/json + {}
            r_load = self._run_control(
                ["--runtime", "strata", "--strata-url", srv.url, "--", "load", "demo-model"],
                env_extra={"STRATA_API_KEY": "ctrl-secret"},
            )
            self.assertEqual(r_load.returncode, 0, r_load.stdout)
            self.assertTrue(json.loads(r_load.stdout)["ok"])
            self.assertTrue(state["loaded"])
            post_loads = [q for q in srv.requests if q["method"] == "POST" and q["path"] == "/load"]
            self.assertEqual(len(post_loads), 1)
            self.assertEqual(post_loads[0]["headers"].get("content-type"), "application/json")
            self.assertEqual(post_loads[0]["body"], b"{}")

            # unload while busy returns 409 error
            state["in_flight"] = 1
            r_busy = self._run_control(
                ["--runtime", "strata", "--strata-url", srv.url, "--", "unload", "demo-model"],
                env_extra={"STRATA_API_KEY": "ctrl-secret"},
            )
            self.assertEqual(r_busy.returncode, 1)
            self.assertIn("request is running", json.loads(r_busy.stdout)["error"])

            # unload when idle succeeds
            state["in_flight"] = 0
            r_unload = self._run_control(
                ["--runtime", "strata", "--strata-url", srv.url, "--", "unload", "demo-model"],
                env_extra={"STRATA_API_KEY": "ctrl-secret"},
            )
            self.assertEqual(r_unload.returncode, 0, r_unload.stdout)
            self.assertFalse(state["loaded"])

            # 503 load failure surfaces Strata's message
            state["load_status"] = 503
            state["load_error"] = "the GPU is in use by another program"
            r_503 = self._run_control(
                ["--runtime", "strata", "--strata-url", srv.url, "--", "load", "demo-model"],
                env_extra={"STRATA_API_KEY": "ctrl-secret"},
            )
            self.assertEqual(r_503.returncode, 1)
            self.assertIn("GPU is in use", json.loads(r_503.stdout)["error"])

    def test_control_list_skips_secret_reads_and_telemetry_key_blocks_full_key_discovery(self):
        control = load_script(ROOT / "bin" / "burnbar-local-control", "strata_test_control_ro")
        state = {"api_key": "full-secret-never-use", "telemetry_key": "ro-telem-key",
                 "loaded": False, "in_flight": 0, "model": "demo-model"}
        with tempfile.TemporaryDirectory() as tmp, MockServer(make_strata_handler(state)) as srv:
            root = Path(tmp)
            home_dir = root / "home"
            home_dir.mkdir()
            launch_dir = root / "state" / "strata" / "launch"
            launch_dir.mkdir(parents=True)
            (launch_dir / "profile.json").write_text(json.dumps({
                "port": srv.port, "model_name": "demo-model", "api_key": "full-secret-never-use",
            }))
            # list must never read secret files at all.
            import io
            with mock.patch.object(control, "strata_api_key", side_effect=AssertionError("list must not read keys")), \
                 mock.patch("sys.stdout", new_callable=io.StringIO):
                rc = control.handle_strata("list", None, srv.url, "localhost")
            self.assertEqual(rc, 0)

            # With explicit STRATA_TELEMETRY_KEY set (and no STRATA_API_KEY),
            # load must refuse instead of discovering the full key from launch config.
            r_ro = self._run_control(
                ["--runtime", "strata", "--strata-url", srv.url, "--", "load", "demo-model"],
                env_extra={
                    "HOME": str(home_dir),
                    "XDG_STATE_HOME": str(root / "state"),
                    "XDG_CONFIG_HOME": str(root / "config"),
                    "STRATA_TELEMETRY_KEY": "ro-telem-key",
                },
            )
            self.assertEqual(r_ro.returncode, 1)
            self.assertIn("STRATA_API_KEY", json.loads(r_ro.stdout)["error"])
            self.assertFalse(state["loaded"])
            self.assertNotIn("full-secret-never-use", r_ro.stdout + r_ro.stderr)


class StrataCollectorMeteringTests(unittest.TestCase):
    def _run_collect(self, tmp_root: Path, strata_url: str, now_ms: int, env_extra=None, extra_args=None, runtime="strata"):
        state_home = tmp_root / "state"
        cache_home = tmp_root / "cache"
        data_home = tmp_root / "data"
        home_dir = tmp_root / "home"
        home_dir.mkdir(exist_ok=True)
        env = {
            "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
            "HOME": str(home_dir),
            "XDG_STATE_HOME": str(state_home),
            "XDG_CACHE_HOME": str(cache_home),
            "XDG_DATA_HOME": str(data_home),
            "BURNBAR_NOW_MS": str(now_ms),
        }
        if env_extra:
            env.update(env_extra)
        run = subprocess.run(
            [
                sys.executable, str(ROOT / "bin" / "burnbar-collect"),
                "--window", "300", "--buckets", "12",
                "--meter-host", "localhost",
                "--local-runtime", runtime,
                "--strata-url", strata_url,
                "--print",
            ] + list(extra_args or []),
            capture_output=True, text=True, env=env, timeout=20,
        )
        self.assertEqual(run.returncode, 0, run.stderr)
        return json.loads(run.stdout)

    def test_native_metrics_split_dedupe_and_restart_survival(self):
        now_s = 1789000500
        now_ms = now_s * 1000
        state = {
            "instance_id": "inst-A",
            "model": "demo-model",
            "requests": [
                {"id": "req-1", "time": now_s - 120, "prompt_tokens": 1000, "reused": 600, "output_tokens": 250, "finish": "stop"},
                {"id": "req-2", "time": now_s - 60, "prompt_tokens": 300, "reused": None, "output_tokens": 100, "finish": "stop"},
            ],
        }
        with tempfile.TemporaryDirectory() as tmp, MockServer(make_strata_handler(state)) as srv:
            root = Path(tmp)
            # First poll: fresh_in = (1000-600) + 300 = 700; out = 350; cached = 600; total = 1050.
            d1 = self._run_collect(root, srv.url, now_ms)
            loc = d1["local"]
            self.assertTrue(loc["available"])
            self.assertEqual(loc["turns"], 2)
            self.assertEqual(loc["total"], 1050)
            self.assertEqual(loc["split"], {"input": 700, "cacheWrite": 0, "output": 350, "cacheRead": 600})
            self.assertEqual(loc["byModel"], {"demo-model": 1050})

            # Second poll with identical requests must NOT double-count.
            d2 = self._run_collect(root, srv.url, now_ms + 5000)
            self.assertEqual(d2["local"]["total"], 1050)
            self.assertEqual(d2["local"]["turns"], 2)

            # Strata server restarts (new instance_id + new req-1): prior points survive and new req-1 adds cleanly.
            state["instance_id"] = "inst-B"
            state["requests"] = [
                {"id": "req-1", "time": now_s - 10, "prompt_tokens": 500, "reused": 200, "output_tokens": 50, "finish": "stop"},
            ]
            d3 = self._run_collect(root, srv.url, now_ms + 10000)
            self.assertEqual(d3["local"]["turns"], 3)
            self.assertEqual(d3["local"]["total"], 1050 + 350)
            self.assertEqual(d3["local"]["split"]["cacheRead"], 600 + 200)

    def test_environment_proxy_is_not_used_for_strata_metering(self):
        now_s = 1789000500
        state = {
            "model": "demo-model",
            "requests": [
                {"id": "r1", "time": now_s - 30, "prompt_tokens": 100, "reused": 0, "output_tokens": 20, "finish": "stop"},
            ],
        }

        def proxy_handler(method, path, headers, body):
            return 502, {"error": "proxy must not be used"}, {}

        with tempfile.TemporaryDirectory() as tmp, MockServer(proxy_handler) as proxy, \
             MockServer(make_strata_handler(state)) as srv:
            data = self._run_collect(Path(tmp), srv.url, now_s * 1000, env_extra={
                "http_proxy": proxy.url, "HTTP_PROXY": proxy.url, "no_proxy": "", "NO_PROXY": "",
            })
            self.assertTrue(data["local"]["available"])
            self.assertEqual(data["local"]["total"], 120)
            self.assertEqual(proxy.requests, [])

    def test_explicit_telemetry_key_does_not_discover_full_key_in_launch_config(self):
        now_s = 1789000500
        state = {
            "api_key": "full-secret-never-use",
            "telemetry_key": "ro-telem-key",
            "model": "demo-model",
            "requests": [
                {"id": "r1", "time": now_s - 30, "prompt_tokens": 400, "reused": 100, "output_tokens": 80, "finish": "stop"},
            ],
        }
        with tempfile.TemporaryDirectory() as tmp, MockServer(make_strata_handler(state)) as srv:
            root = Path(tmp)
            launch_dir = root / "state" / "strata" / "launch"
            launch_dir.mkdir(parents=True)
            (launch_dir / "profile.json").write_text(json.dumps({
                "port": srv.port,
                "model_name": "demo-model",
                "api_key": "full-secret-never-use",
                "telemetry_read_key": "ro-telem-key",
            }))
            data = self._run_collect(root, srv.url, now_s * 1000,
                                     env_extra={"STRATA_TELEMETRY_KEY": "ro-telem-key"})
            paths = [r["path"] for r in srv.requests]
            auths = [r["headers"].get("authorization") for r in srv.requests]
        self.assertTrue(data["local"]["available"])
        self.assertEqual(data["local"]["total"], 380)
        self.assertIn("/v1/telemetry", paths)
        self.assertNotIn("/metrics?requests=all", paths)
        self.assertEqual(auths[paths.index("/v1/telemetry")], "Bearer ro-telem-key")
        self.assertNotIn("full-secret-never-use", json.dumps(data))

    def test_telemetry_key_fallback_and_auth_failure_honesty(self):
        now_s = 1789000500
        now_ms = now_s * 1000
        state = {
            "api_key": "full-secret-never-leak",
            "telemetry_key": "ro-telem-key",
            "model": "demo-model",
            "requests": [
                {"id": "r1", "time": now_s - 30, "prompt_tokens": 400, "reused": 100, "output_tokens": 80, "finish": "stop"},
            ],
        }
        with tempfile.TemporaryDirectory() as tmp, MockServer(make_strata_handler(state)) as srv:
            root = Path(tmp)
            # Read-only STRATA_TELEMETRY_KEY works via /v1/telemetry.
            d_ro = self._run_collect(root, srv.url, now_ms, env_extra={"STRATA_TELEMETRY_KEY": "ro-telem-key"})
            self.assertTrue(d_ro["local"]["available"])
            self.assertEqual(d_ro["local"]["total"], 380)
            self.assertEqual(d_ro["local"]["split"]["cacheRead"], 100)

            # Missing key reports available=False cleanly without leaking secrets.
            d_no = self._run_collect(root, srv.url, now_ms + 5000)
            self.assertFalse(d_no["local"]["available"])
            self.assertIn("STRATA_API_KEY", d_no["local"]["reason"])
            self.assertNotIn("full-secret-never-leak", json.dumps(d_no))

    def test_rejected_api_key_falls_back_to_discovered_telemetry_key(self):
        now_s = 1789000500
        state = {
            "api_key": "right-full-key",
            "telemetry_key": "ro-telem-key",
            "model": "demo-model",
            "requests": [
                {"id": "r1", "time": now_s - 30, "prompt_tokens": 400, "reused": 100, "output_tokens": 80, "finish": "stop"},
            ],
        }
        with tempfile.TemporaryDirectory() as tmp, MockServer(make_strata_handler(state)) as srv:
            root = Path(tmp)
            # Zero-config discovery source: a launch preset under the test
            # HOME carrying only the read-only key.
            preset_dir = root / "home" / ".config" / "strata" / "launch-presets"
            preset_dir.mkdir(parents=True)
            (preset_dir / "profile.json").write_text(json.dumps({
                "port": srv.port,
                "model_name": "demo-model",
                "telemetry_read_key": "ro-telem-key",
            }))
            data = self._run_collect(root, srv.url, now_s * 1000,
                                     env_extra={"STRATA_API_KEY": "stale-wrong-key"})
            paths = [r["path"] for r in srv.requests]
            auths = [r["headers"].get("authorization") for r in srv.requests]
        self.assertTrue(data["local"]["available"])
        self.assertEqual(data["local"]["total"], 380)
        self.assertIn("/v1/telemetry", paths)
        self.assertEqual(auths[paths.index("/v1/telemetry")], "Bearer ro-telem-key")
        self.assertNotIn("stale-wrong-key", json.dumps(data))

    def test_unmatched_discovered_preset_key_is_never_sent(self):
        now_s = 1789000500
        state = {
            "api_key": "right-full-key",
            "model": "demo-model",
            "requests": [
                {"id": "r1", "time": now_s - 30, "prompt_tokens": 100, "reused": 0, "output_tokens": 20, "finish": "stop"},
            ],
        }
        with tempfile.TemporaryDirectory() as tmp, MockServer(make_strata_handler(state)) as srv:
            root = Path(tmp)
            preset_dir = root / "home" / ".config" / "strata" / "launch-presets"
            preset_dir.mkdir(parents=True)
            (preset_dir / "unmatched.json").write_text(json.dumps({
                "port": 1, "model_name": "other-model", "api_key": "unmatched-secret",
            }))
            data = self._run_collect(root, srv.url, now_s * 1000)
            auths = [r["headers"].get("authorization") for r in srv.requests]
        self.assertFalse(data["local"]["available"])
        self.assertIn("STRATA_API_KEY", data["local"]["reason"])
        self.assertNotIn("Bearer unmatched-secret", auths)
        self.assertNotIn("unmatched-secret", json.dumps(data))

    def test_auto_detect_uses_configured_ollama_url(self):
        now_s = 1789000500
        strata_state = {
            "loaded": True,
            "model": "demo-model",
            "requests": [
                {"id": "r1", "time": now_s - 30, "prompt_tokens": 100, "reused": 0, "output_tokens": 20, "finish": "stop"},
            ],
        }
        # Both runtimes loaded, Ollama on a non-default port: auto must see
        # the configured Ollama URL and refuse to pick, not fall through to
        # Strata metering as it would probing only the default port.
        with tempfile.TemporaryDirectory() as tmp, \
             MockServer(make_ollama_handler([{"name": "llama3.2:3b"}])) as ollama_srv, \
             MockServer(make_strata_handler(strata_state)) as strata_srv:
            data = self._run_collect(
                Path(tmp), strata_srv.url, now_s * 1000, runtime="auto",
                extra_args=["--ollama-url", ollama_srv.url],
            )
        self.assertFalse(data["local"]["available"])
        self.assertIn("Both Ollama and Strata", data["local"]["reason"])

    def test_auto_detect_rejects_invalid_ollama_url_schemes_and_credentials(self):
        now_s = 1789000500
        strata_state = {
            "loaded": True,
            "model": "demo-model",
            "requests": [
                {"id": "r1", "time": now_s - 30, "prompt_tokens": 100, "reused": 0, "output_tokens": 20, "finish": "stop"},
            ],
        }
        with tempfile.TemporaryDirectory() as tmp, MockServer(make_strata_handler(strata_state)) as strata_srv:
            root = Path(tmp)
            # A file:// URL pointing at a crafted /api/ps JSON must be rejected.
            fake_dir = root / "fake" / "api"
            fake_dir.mkdir(parents=True)
            (fake_dir / "ps").write_text(json.dumps({"models": [{"name": "injected"}]}))
            for bad_ollama in (
                "file://" + str(root / "fake"),
                "http://user:pass@127.0.0.1:11434",
                "http://127.0.0.1:11434?x=1",
            ):
                with self.subTest(bad_ollama=bad_ollama):
                    data = self._run_collect(
                        root, strata_srv.url, now_s * 1000, runtime="auto",
                        extra_args=["--ollama-url", bad_ollama],
                    )
                    self.assertTrue(data["local"]["available"])
                    self.assertEqual(data["local"]["total"], 120)

    def test_strata_cache_survives_outage_unload_and_ambiguous_under_auto(self):
        now_s = 1789000500
        now_ms = now_s * 1000
        strata_state = {
            "instance_id": "inst-keep",
            "loaded": True,
            "model": "demo-model",
            "requests": [
                {"id": "req-1", "time": now_s - 120, "prompt_tokens": 500, "reused": 100, "output_tokens": 50, "finish": "stop"},
            ],
        }
        ollama_models = []
        with tempfile.TemporaryDirectory() as tmp, \
             MockServer(make_ollama_handler(ollama_models)) as ollama_srv:
            root = Path(tmp)
            with MockServer(make_strata_handler(strata_state)) as strata_srv:
                strata_url = strata_srv.url
                # 1. Strata loaded, Ollama idle -> auto picks Strata (450 tokens).
                d1 = self._run_collect(root, strata_url, now_ms, runtime="auto",
                                       extra_args=["--ollama-url", ollama_srv.url])
                self.assertTrue(d1["local"]["available"])
                self.assertEqual(d1["local"]["total"], 450)

                # 2. Both loaded -> ambiguous: scan-cache keeps strata points AND
                # totals do not dip while ambiguous.
                ollama_models.append({"name": "llama3.2:3b"})
                d_amb = self._run_collect(root, strata_url, now_ms + 5000, runtime="auto",
                                          extra_args=["--ollama-url", ollama_srv.url])
                self.assertFalse(d_amb["local"]["available"])
                self.assertEqual(d_amb["local"]["total"], 450)

                # 3. Unload both -> auto picks idle Ollama, yet prior Strata tokens
                # remain cached and counted in the trailing window.
                ollama_models.clear()
                strata_state["loaded"] = False
                d_unloaded = self._run_collect(root, strata_url, now_ms + 10000, runtime="auto",
                                               extra_args=["--ollama-url", ollama_srv.url])
                self.assertEqual(d_unloaded["local"]["total"], 450)

            # 4. A --no-local poll (as Service.qml emits before GPU discovery or
            # while sameBoxAsHex suppresses the lane) must NOT wipe strata cache.
            d_nolocal = self._run_collect(root, strata_url, now_ms + 12000, runtime="auto",
                                          extra_args=["--no-local"])
            self.assertFalse(d_nolocal["local"]["available"])

            # 5. Strata server is still down (outage) and Ollama is unreachable:
            # auto still uses the cached Strata points and reports Strata unreachable.
            d_outage = self._run_collect(root, strata_url, now_ms + 15000, runtime="auto",
                                         extra_args=["--ollama-url", "http://127.0.0.1:1"])
            self.assertFalse(d_outage["local"]["available"])
            self.assertIn("Strata unreachable", d_outage["local"]["reason"])
            self.assertEqual(d_outage["local"]["total"], 450)

    def test_metrics_to_telemetry_fallback_and_upgrade_never_double_count(self):
        now_s = 1789000500
        now_ms = now_s * 1000
        state = {
            "instance_id": "inst-uuid-1",
            "started": 1789000000,
            "api_key": "full-key",
            "telemetry_key": "ro-key",
            "model": "demo-model",
            "requests": [
                {"id": "req-1", "time": now_s - 60, "prompt_tokens": 300, "reused": 100, "output_tokens": 50, "finish": "stop"},
            ],
        }
        with tempfile.TemporaryDirectory() as tmp, MockServer(make_strata_handler(state)) as srv:
            root = Path(tmp)
            # Poll 1 via /metrics?requests=all (uses instance_id="inst-uuid-1")
            d1 = self._run_collect(root, srv.url, now_ms, env_extra={"STRATA_API_KEY": "full-key"})
            self.assertEqual(d1["local"]["total"], 250)
            self.assertEqual(d1["local"]["turns"], 1)

            # Poll 2 switches/falls back to /v1/telemetry (only has boot_time=1789000000)
            # plus one new request: req-1 must NOT be double-counted.
            state["requests"].append(
                {"id": "req-2", "time": now_s - 30, "prompt_tokens": 200, "reused": 0, "output_tokens": 40, "finish": "stop"}
            )
            d2 = self._run_collect(root, srv.url, now_ms + 5000, env_extra={"STRATA_TELEMETRY_KEY": "ro-key"})
            self.assertEqual(d2["local"]["total"], 250 + 240)
            self.assertEqual(d2["local"]["turns"], 2)

        # Reverse direction: Poll 1 via /v1/telemetry, Poll 2 upgrades to /metrics?requests=all.
        with tempfile.TemporaryDirectory() as tmp2, MockServer(make_strata_handler(state)) as srv2:
            root2 = Path(tmp2)
            d_tel = self._run_collect(root2, srv2.url, now_ms, env_extra={"STRATA_TELEMETRY_KEY": "ro-key"})
            self.assertEqual(d_tel["local"]["turns"], 2)
            self.assertEqual(d_tel["local"]["total"], 490)
            d_met = self._run_collect(root2, srv2.url, now_ms + 5000, env_extra={"STRATA_API_KEY": "full-key"})
            self.assertEqual(d_met["local"]["turns"], 2)
            self.assertEqual(d_met["local"]["total"], 490)


if __name__ == "__main__":
    unittest.main()

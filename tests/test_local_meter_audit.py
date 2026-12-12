"""Regression suite for local telemetry, local control, ollama-meter, install.sh,
and systemd/doc hardening fixes (LOC-1..LOC-22, SVC-8..SVC-10, PNL-5)."""

import http.client
import io
import json
import os
import socket
import stat
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from unittest import mock

from test_local_scripts import ROOT, FakeResponse, load_script


def free_port(family=socket.AF_INET):
    host = "::1" if family == socket.AF_INET6 else "127.0.0.1"
    with socket.socket(family, socket.SOCK_STREAM) as s:
        s.bind((host, 0))
        return s.getsockname()[1]


def raw_http(host, port, payload, timeout=5.0, family=socket.AF_INET, shutdown_wr=False):
    """Send raw HTTP bytes and return full raw response bytes."""
    with socket.socket(family, socket.SOCK_STREAM) as s:
        s.settimeout(timeout)
        s.connect((host, port))
        s.sendall(payload)
        if shutdown_wr:
            s.shutdown(socket.SHUT_WR)
        chunks = []
        while True:
            try:
                data = s.recv(65536)
            except socket.timeout:
                break
            if not data:
                break
            chunks.append(data)
        return b"".join(chunks)


def parse_raw_status(raw):
    first = raw.split(b"\r\n", 1)[0].decode("latin-1", "replace")
    parts = first.split()
    return int(parts[1]) if len(parts) >= 2 and parts[1].isdigit() else 0


class LocalStatusAuditTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.status = load_script(ROOT / "bin" / "burnbar-local-status", "audit_local_status")

    # LOC-1 & LOC-19: stdin `sh -s` over ssh and POSIX read-based TELEMETRY_SNIPPET
    def test_loc1_telemetry_ssh_and_probe_remote_gpu_use_stdin_sh_s(self):
        ok = mock.Mock(returncode=0, stdout="gpu_load 100\n", stderr="")
        with mock.patch.object(self.status.subprocess, "run", return_value=ok) as run:
            fields, err = self.status.telemetry_ssh("remotebox")
        self.assertEqual(err, "")
        self.assertEqual(fields["gpu"], 10.0)
        argv = run.call_args.args[0]
        self.assertEqual(argv[-3:], ["remotebox", "sh", "-s"])
        self.assertNotIn("-c", argv)
        self.assertEqual(run.call_args.kwargs.get("input"), self.status.TELEMETRY_SNIPPET)

        gpu_ok = mock.Mock(returncode=0, stdout="amd\n", stderr="")
        with mock.patch.object(self.status.subprocess, "run", return_value=gpu_ok) as run:
            info = self.status.probe_remote_gpu("remotebox")
        argv = run.call_args.args[0]
        self.assertEqual(argv[-3:], ["remotebox", "sh", "-s"])
        self.assertNotIn("-c", argv)
        self.assertEqual(run.call_args.kwargs.get("input"), self.status.REMOTE_GPU_SNIPPET)
        self.assertEqual(info, {"hasGpu": True, "gpuName": "AMD", "backend": "amd",
                                "where": "remote", "reason": ""})

    def test_loc19_telemetry_snippet_uses_posix_read_without_cat_forks(self):
        snippet = self.status.TELEMETRY_SNIPPET
        self.assertIn("read -r", snippet)
        self.assertNotIn("cat ", snippet)
        # Validate syntax cleanly with POSIX /bin/sh -n
        check = subprocess.run(["sh", "-n"], input=snippet, capture_output=True, text=True)
        self.assertEqual(check.returncode, 0, check.stderr)

    # LOC-2: non-UTF-8 bytes in /proc/<pid>/comm or /stat must not crash ollama_ticks()
    def test_loc2_ollama_ticks_survives_non_utf8_proc_comm(self):
        with tempfile.TemporaryDirectory() as tmp:
            proc = Path(tmp)
            bad = proc / "100"
            bad.mkdir()
            (bad / "comm").write_bytes(b"weird\xff\xfe\x80proc\n")
            (bad / "stat").write_bytes(b"100 (weird\xff\xfe) S 1 1 1 0 -1 0 0 0 0 0 99 99 0\n")
            good = proc / "101"
            good.mkdir()
            (good / "comm").write_bytes(b"ollama\n")
            (good / "stat").write_bytes(
                b"101 (ollama) S 1 1 1 0 -1 4194560 100 0 0 0 25 17 0 0 20 0 1 0 1000 0 0\n"
            )
            self.assertEqual(self.status.ollama_ticks(str(proc)), 42)

    # LOC-3 / SVC-8: discover_gpu dispatches remote hosts to probe_remote_gpu, AMD remote detection, no local leak
    def test_loc3_discover_gpu_local_vs_remote_dispatch(self):
        with mock.patch.object(self.status, "this_machine_gpu",
                               return_value={"hasGpu": True, "gpuName": "LocalRTX", "backend": "nvidia",
                                             "where": "local", "reason": ""}) as local_fn, \
             mock.patch.object(self.status, "probe_remote_gpu",
                               return_value={"hasGpu": True, "gpuName": "AMD", "backend": "amd",
                                             "where": "remote", "reason": ""}) as remote_fn:
            got_local = self.status.discover_gpu("localhost")
            local_fn.assert_called_once()
            remote_fn.assert_not_called()
            self.assertEqual(got_local["where"], "local")

            local_fn.reset_mock()
            got_remote = self.status.discover_gpu("remotebox")
            local_fn.assert_not_called()
            remote_fn.assert_called_once_with("remotebox")
            self.assertEqual(got_remote["where"], "remote")
            self.assertEqual(got_remote["gpuName"], "AMD")

    def test_loc3_remote_gpu_snippet_detects_amd_pci_classes_and_skips_intel_or_audio(self):
        # Execute REMOTE_GPU_SNIPPET in POSIX sh against synthetic PCI sysfs trees.
        for cls_code in ("0x030000", "0x030200", "0x038000"):
            with self.subTest(pci_class=cls_code):
                with tempfile.TemporaryDirectory() as tmp:
                    root = Path(tmp)
                    intel = root / "0000:00:02.0"
                    intel.mkdir()
                    (intel / "vendor").write_text("0x8086\n")
                    (intel / "class").write_text("0x030000\n")
                    amd_audio = root / "0000:01:00.1"
                    amd_audio.mkdir()
                    (amd_audio / "vendor").write_text("0x1002\n")
                    (amd_audio / "class").write_text("0x040300\n")
                    amd_gpu = root / "0000:01:00.0"
                    amd_gpu.mkdir()
                    (amd_gpu / "vendor").write_text("0x1002\n")
                    (amd_gpu / "class").write_text(cls_code + "\n")

                    script = (self.status.REMOTE_GPU_SNIPPET
                              .replace("/etc/nv_tegra_release", str(root / "no_tegra"))
                              .replace("/sys/bus/pci/devices/*", str(root / "*"))
                              .replace("command -v nvidia-smi", "false"))
                    run = subprocess.run(["sh", "-s"], input=script, capture_output=True, text=True)
                    self.assertEqual(run.returncode, 0, run.stderr)
                    self.assertEqual(run.stdout.strip(), "amd")

        # Intel-only + AMD audio returns "none"
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            intel = root / "0000:00:02.0"
            intel.mkdir()
            (intel / "vendor").write_text("0x8086\n")
            (intel / "class").write_text("0x030000\n")
            amd_audio = root / "0000:01:00.1"
            amd_audio.mkdir()
            (amd_audio / "vendor").write_text("0x1002\n")
            (amd_audio / "class").write_text("0x040300\n")
            script = (self.status.REMOTE_GPU_SNIPPET
                      .replace("/etc/nv_tegra_release", str(root / "no_tegra"))
                      .replace("/sys/bus/pci/devices/*", str(root / "*"))
                      .replace("command -v nvidia-smi", "false"))
            run = subprocess.run(["sh", "-s"], input=script, capture_output=True, text=True)
            self.assertEqual(run.returncode, 0, run.stderr)
            self.assertEqual(run.stdout.strip(), "none")

    def test_loc3_remote_telemetry_never_calls_this_machine_gpu(self):
        with mock.patch.object(self.status, "this_machine_gpu",
                               side_effect=AssertionError("leaked local GPU probe")), \
             mock.patch.object(self.status, "telemetry_ssh", return_value=({"gpu": 15.0}, "")):
            fields, err = self.status.telemetry("remotebox")
        self.assertEqual(err, "")
        self.assertEqual(fields["gpu"], 15.0)

    def test_loc3_main_remote_never_leaks_local_gpu_metadata(self):
        with mock.patch.object(self.status, "this_machine_gpu",
                               side_effect=AssertionError("must not inspect local GPU for remote")), \
             mock.patch.object(self.status, "probe_remote_gpu",
                               return_value={"hasGpu": False, "gpuName": "", "backend": "none",
                                             "where": "none", "reason": "no discrete GPU on remotebox"}), \
             mock.patch.object(sys, "argv", ["burnbar-local-status", "--host", "remotebox", "--url", "http://remotebox:11434"]), \
             mock.patch("sys.stdout", new_callable=io.StringIO) as out:
            rc = self.status.main()
        self.assertEqual(rc, 0)
        data = json.loads(out.getvalue())
        self.assertFalse(data["hasGpu"])
        self.assertEqual(data["where"], "none")
        self.assertNotIn("local", json.dumps(data))

    # LOC-15: normalize_url rejects control chars, whitespace, and non-http schemes; HTTPException caught
    def test_loc15_normalize_url_and_http_exception(self):
        bad_urls = (
            "file:/etc/passwd",
            "file:11434",
            "ftp:example.com",
            "javascript:alert(1)",
            "unix:/var/run/ollama.sock",
            "http://host:11434\r\nX-Injected: 1",
            "http://host:11434\n",
            "http://host:11434\t",
            "http://host:11434\x00",
            "http://host:11434\x7f",
            "http://host:11434/a b",
            "host:11434/has space",
        )
        for bad in bad_urls:
            with self.subTest(url=bad):
                with self.assertRaises(ValueError):
                    self.status.normalize_url(bad)

        self.assertEqual(self.status.normalize_url("nano:11434"), "http://nano:11434")
        self.assertEqual(self.status.normalize_url("[::1]:11434"), "http://[::1]:11434")
        self.assertEqual(self.status.normalize_url("127.0.0.1:11434/"), "http://127.0.0.1:11434")

        with mock.patch.object(self.status.urllib.request, "urlopen",
                               side_effect=http.client.RemoteDisconnected("closed")):
            self.assertEqual(self.status.ollama_version("http://127.0.0.1:11434"), "")

        with mock.patch.object(self.status, "discover_gpu",
                               return_value={"hasGpu": True, "gpuName": "AMD", "backend": "amd",
                                             "where": "local", "reason": ""}), \
             mock.patch.object(self.status.urllib.request, "urlopen",
                               side_effect=http.client.BadStatusLine("bad")), \
             mock.patch.object(sys, "argv", ["burnbar-local-status", "--host", "localhost"]), \
             mock.patch("sys.stdout", new_callable=io.StringIO) as out:
            rc = self.status.main()
        self.assertEqual(rc, 0)
        data = json.loads(out.getvalue())
        self.assertFalse(data["online"])
        self.assertIn("bad", data["error"])

    # LOC-20: pci_compute_gpus sorted deterministically
    def test_loc20_pci_compute_gpus_sorted(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for name, vendor in (("0000:05:00.0", "0x10de"), ("0000:01:00.0", "0x1002"), ("0000:03:00.0", "0x10de")):
                d = root / name
                d.mkdir()
                (d / "class").write_text("0x030000\n")
                (d / "vendor").write_text(vendor + "\n")
            found = self.status.pci_compute_gpus(root)
            self.assertEqual([f["id"] for f in found], ["0000:01:00.0", "0000:03:00.0", "0000:05:00.0"])

    # LOC-21: empty env vars fallback + --discover invalid host emits reason alongside error
    def test_loc21_empty_env_vars_and_discover_invalid_host_reason(self):
        env = dict(os.environ, OLLAMA_HOST="", BURNBAR_LOCAL_HOST="")
        for cli_args in (["--discover", "--host=-bad"], ["--discover", "--host", "bad host"]):
            with self.subTest(cli_args=cli_args):
                run = subprocess.run(
                    [sys.executable, str(ROOT / "bin/burnbar-local-status"), *cli_args],
                    env=env, capture_output=True, text=True, timeout=10,
                )
                self.assertEqual(run.returncode, 0, run.stderr)
                data = json.loads(run.stdout)
                self.assertFalse(data["hasGpu"])
                self.assertTrue(data.get("reason"))
                self.assertEqual(data["reason"], data["error"])

        # Empty env vars must fall back to localhost / 127.0.0.1:11434 instead of empty string error
        with mock.patch.dict(os.environ, {"OLLAMA_HOST": "", "BURNBAR_LOCAL_HOST": ""}), \
             mock.patch.object(self.status, "discover_gpu",
                               return_value={"hasGpu": False, "gpuName": "", "backend": "none",
                                             "where": "none", "reason": "no discrete GPU"}) as disc, \
             mock.patch.object(sys, "argv", ["burnbar-local-status", "--discover"]), \
             mock.patch("sys.stdout", new_callable=io.StringIO):
            self.status.main()
        disc.assert_called_once_with("localhost")


class LocalControlAuditTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.status = load_script(ROOT / "bin" / "burnbar-local-status", "audit_ctl_status")
        cls.control = load_script(ROOT / "bin" / "burnbar-local-control", "audit_local_control")

    # LOC-15
    def test_loc15_control_normalize_url_rejects_control_chars_and_non_http_schemes(self):
        for bad in ("file:/etc/passwd", "ftp:box", "http://box:11434\r\nEvil: 1",
                    "http://box:11434/a b", "box:11434\x00", "http://box:11434\x7f"):
            with self.subTest(url=bad):
                with self.assertRaises(ValueError):
                    self.control.normalize_url(bad)

    # LOC-16 / SVC-9
    def test_loc16_is_local_host_matches_status_and_prepare_local_vs_remote(self):
        for host in ("localhost", "127.0.0.1", "::1", socket.gethostname(),
                     "remotebox", "user@remotebox", ""):
            self.assertEqual(self.control.is_local_host(host), self.status.is_local_host(host))

        # Local host with absent script: returns "" and NEVER runs ssh or sudo
        with mock.patch.object(self.control.os, "access", return_value=False), \
             mock.patch.object(self.control.subprocess, "run", side_effect=AssertionError("must not fork")):
            self.assertEqual(self.control.prepare("localhost"), "")

        # Local host with executable script: runs sudo locally without ssh
        ok = mock.Mock(returncode=0, stdout="", stderr="")
        with mock.patch.object(self.control.os, "access", return_value=True), \
             mock.patch.object(self.control.subprocess, "run", return_value=ok) as run:
            self.assertEqual(self.control.prepare("localhost"), "")
        self.assertEqual(run.call_args.args[0], ["sudo", "-n", "/usr/local/bin/ollama-prepare.sh"])

        # Remote host uses `[ ! -x ... ] || sudo -n ...` so absent script exits 0 cleanly
        with mock.patch.object(self.control.subprocess, "run", return_value=ok) as run:
            self.assertEqual(self.control.prepare("remotebox"), "")
        argv = run.call_args.args[0]
        self.assertEqual(argv[0], "ssh")
        self.assertEqual(argv[argv.index("--") + 1], "remotebox")
        self.assertEqual(argv[-1], "[ ! -x /usr/local/bin/ollama-prepare.sh ] || sudo -n /usr/local/bin/ollama-prepare.sh")
        # Prove shell command returns 0 when script does not exist
        sh_check = subprocess.run(
            ["sh", "-c", "[ ! -x /nonexistent/ollama-prepare.sh ] || false"],
            capture_output=True, text=True,
        )
        self.assertEqual(sh_check.returncode, 0)

    # LOC-16 + LOC-21: aligned defaults, empty env vars, bool size rejected
    def test_loc16_loc21_defaults_empty_env_and_bool_size_rejected(self):
        tags = {"models": [{"name": "m1", "size": True}, {"name": "m2", "size": 4096}]}
        ps = {"models": []}
        with mock.patch.dict(os.environ, {"OLLAMA_HOST": "", "BURNBAR_LOCAL_HOST": ""}), \
             mock.patch.object(self.control, "request", side_effect=[tags, ps]) as req_fn, \
             mock.patch.object(sys, "argv", ["burnbar-local-control", "list"]), \
             mock.patch("sys.stdout", new_callable=io.StringIO) as out:
            rc = self.control.main()
        self.assertEqual(rc, 0)
        self.assertEqual(req_fn.call_args_list[0].args, ("http://127.0.0.1:11434", "/api/tags"))
        data = json.loads(out.getvalue())
        self.assertTrue(data["ok"])
        sizes = {m["name"]: m["size"] for m in data["models"]}
        self.assertEqual(sizes, {"m1": 0, "m2": 4096})


class MeterUnitAuditTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.meter = load_script(ROOT / "nano" / "ollama-meter.py", "audit_ollama_meter")

    def setUp(self):
        self.orig_records = list(self.meter._records)
        self.orig_usage_file = self.meter.USAGE_FILE
        self.orig_rotate = self.meter.USAGE_ROTATE_BYTES
        self.orig_trusted = self.meter.TRUSTED_PROXIES
        self.meter._records.clear()

    def tearDown(self):
        self.meter._records[:] = self.orig_records
        self.meter.USAGE_FILE = self.orig_usage_file
        self.meter.USAGE_ROTATE_BYTES = self.orig_rotate
        self.meter.TRUSTED_PROXIES = self.orig_trusted

    # LOC-8: >64 KiB JSON body regex fallback
    def test_loc8_large_json_tail_regex_fallback(self):
        pad = ",".join(["0.123456"] * 12000)
        embed_body = ('{"model":"nomic-embed-text","embeddings":[[' + pad + ']],"prompt_eval_count":42}').encode()
        self.assertGreater(len(embed_body), self.meter.TAIL_BYTES)
        tail = embed_body[-self.meter.TAIL_BYTES:]
        self.assertEqual(self.meter.counts_from_tail(tail)[:2], (42, -1))

        ctx = ",".join(["12345"] * 14000)
        gen_body = ('{"model":"llama3","context":[' + ctx + '],"prompt_eval_count":33,"eval_count":137,"done_reason":"stop"}').encode()
        self.assertGreater(len(gen_body), self.meter.TAIL_BYTES)
        p, e, _m, reason, _err = self.meter.parse_tail(gen_body[-self.meter.TAIL_BYTES:])
        self.assertEqual((p, e, reason), (33, 137, "stop"))

        openai_body = ('{"id":"x","data":"' + "a" * 70000 + '","usage":{"prompt_tokens":12,"completion_tokens":34}}').encode()
        self.assertEqual(self.meter.counts_from_tail(openai_body[-self.meter.TAIL_BYTES:])[:2], (12, 34))

        # Valid JSON with no counts must NOT trigger regex fallback against quoted response text
        valid_no_counts = json.dumps({"error": "boom", "detail": '"prompt_eval_count": 99'}).encode()
        self.assertEqual(self.meter.counts_from_tail(valid_no_counts), (-1, -1, ""))

    # LOC-6: concurrent record_usage rotation + append is race-free
    def test_loc6_concurrent_record_usage_rotation_is_thread_safe(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "usage.jsonl"
            self.meter.USAGE_FILE = str(path)
            self.meter.USAGE_ROTATE_BYTES = 256
            errors = []
            now = int(time.time() * 1000)

            def worker(tid):
                try:
                    for i in range(40):
                        self.meter.record_usage((now + tid * 1000 + i, "m", "c", 200, 10, 5, 100), persist=True)
                except Exception as exc:
                    errors.append(exc)

            threads = [threading.Thread(target=worker, args=(i,)) for i in range(8)]
            for t in threads:
                t.start()
            for t in threads:
                t.join()
            self.assertEqual(errors, [])
            for p in (path, Path(str(path) + ".1")):
                if p.exists():
                    for line in p.read_text(encoding="utf-8").splitlines():
                        rec = json.loads(line)
                        self.assertTrue(self.meter._valid_record(rec), rec)

    # LOC-11: load_usage skips empty USAGE_FILE and validates all 7 fields strictly
    def test_loc11_load_usage_empty_and_strict_validation(self):
        with tempfile.TemporaryDirectory() as tmp:
            old_cwd = os.getcwd()
            try:
                os.chdir(tmp)
                # Poison ".1" in cwd; empty USAGE_FILE must NEVER open it!
                now = int(time.time() * 1000)
                Path(".1").write_text(json.dumps([now, "poison", "c", 200, 99, 99, 10]) + "\n")
                self.meter.USAGE_FILE = ""
                self.meter.load_usage()
                self.assertEqual(self.meter._records, [])
            finally:
                os.chdir(old_cwd)

        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "usage.jsonl"
            now = int(time.time() * 1000)
            lines = [
                json.dumps([True, "m", "c", 200, 10, 5, 10]),         # bool ts
                json.dumps([now, "m", "c", 200, False, 5, 10]),       # bool prompt
                json.dumps([now, 123, "c", 200, 10, 5, 10]),          # non-str model
                json.dumps([now, "m", None, 200, 10, 5, 10]),         # non-str client
                json.dumps([now, "m", "c", 200, 10.5, 5, 10]),        # float prompt
                json.dumps([now, "m", "c", 200, 10, 5]),              # wrong length
                "not json",
                json.dumps([now, "good", "127.0.0.1", 200, 10, 5, 42]),
            ]
            path.write_text("\n".join(lines) + "\n")
            self.meter.USAGE_FILE = str(path)
            self.meter.load_usage()
            self.assertEqual(len(self.meter._records), 1)
            self.assertEqual(self.meter._records[0][1], "good")

    # LOC-12: client_name honors forwarding headers only for trusted proxies
    def test_loc12_client_name_trusted_proxies(self):
        def call_client_name(peer_ip, headers):
            dummy = object.__new__(self.meter.Proxy)
            dummy.client_address = (peer_ip, 12345)
            dummy.headers = headers
            return dummy.client_name()

        spoof = {"Tailscale-User-Login": "admin@example.com", "X-Forwarded-For": "1.2.3.4"}
        self.assertEqual(call_client_name("127.0.0.1", spoof), "admin@example.com")
        self.assertEqual(call_client_name("::1", {"X-Forwarded-For": "10.0.0.2, 10.0.0.3"}), "10.0.0.2")
        self.assertEqual(call_client_name("192.168.1.50", spoof), "192.168.1.50")
        self.assertEqual(call_client_name("100.64.0.99", spoof), "100.64.0.99")

        self.meter.TRUSTED_PROXIES = self.meter._parse_trusted_proxies("10.0.0.5, 100.64.0.9")
        self.assertEqual(call_client_name("10.0.0.5", spoof), "admin@example.com")
        self.assertEqual(call_client_name("10.0.0.6", spoof), "10.0.0.6")

    # LOC-14: split_hostport IPv6 & empty host
    def test_loc14_split_hostport_and_ipv6_server(self):
        self.assertEqual(self.meter.split_hostport("[::1]:11434", 9999), ("::1", 11434))
        self.assertEqual(self.meter.split_hostport("[::]:11434", 9999), ("::", 11434))
        self.assertEqual(self.meter.split_hostport("::1", 11434), ("::1", 11434))
        self.assertEqual(self.meter.split_hostport(":11434", 9999), ("0.0.0.0", 11434))
        self.assertEqual(self.meter.split_hostport("localhost", 11434), ("localhost", 11434))
        self.assertEqual(self.meter.split_hostport("", 11434), ("0.0.0.0", 11434))
        with self.assertRaises(ValueError):
            self.meter.split_hostport("[::1", 11434)

        srv = self.meter.Server(("::1", 0), self.meter.Proxy, bind_and_activate=False)
        try:
            self.assertEqual(srv.address_family, socket.AF_INET6)
        finally:
            srv.server_close()

    # LOC-18: HTTPConnection always closed even if getresponse raises
    def test_loc18_upstream_connection_closed_on_getresponse_error(self):
        fake_conn = mock.Mock()
        fake_conn.request.return_value = None
        fake_conn.getresponse.side_effect = http.client.BadStatusLine("broken")

        dummy = object.__new__(self.meter.Proxy)
        dummy.command = "GET"
        dummy.path = "/api/version"
        dummy.headers = http.client.HTTPMessage()
        dummy.client_address = ("127.0.0.1", 12345)
        dummy.send_error_json = mock.Mock()

        with mock.patch.object(self.meter.http.client, "HTTPConnection", return_value=fake_conn):
            dummy.relay_metered(time.monotonic(), b"", False)
        fake_conn.close.assert_called_once()
        dummy.send_error_json.assert_called_once()


class MeterLiveProxyAuditTests(unittest.TestCase):
    """Live socket tests against an in-process Server + custom raw upstream."""

    @classmethod
    def setUpClass(cls):
        cls.meter = load_script(ROOT / "nano" / "ollama-meter.py", "audit_live_meter")

    def setUp(self):
        self.orig_upstream = self.meter.UPSTREAM
        self.orig_max_body = self.meter.MAX_BODY_BYTES
        self.orig_client_timeout = self.meter.CLIENT_TIMEOUT
        self.orig_conc = self.meter._concurrency
        self.orig_usage_file = self.meter.USAGE_FILE
        self.orig_log = self.meter.log
        self.meter.log = lambda _line: None
        self.meter.USAGE_FILE = ""
        self.meter._records.clear()
        self.meter._inflight = 0

        self.upstream_hits = []
        self.upstream_headers = []
        self.upstream_bodies = []
        self.upstream_mode = "normal"

        outer = self

        class StubUpstream(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *_a):
                pass

            def handle_any(self):
                outer.upstream_hits.append((self.command, self.path))
                outer.upstream_headers.append(list(self.headers.items()))
                cl = int(self.headers.get("Content-Length") or 0)
                body = self.rfile.read(cl) if cl > 0 else b""
                outer.upstream_bodies.append(body)
                mode = outer.upstream_mode
                if mode == "204":
                    self.send_response(204)
                    self.send_header("Connection", "close")
                    self.end_headers()
                    return
                if mode == "304":
                    self.send_response(304)
                    self.send_header("Connection", "close")
                    self.end_headers()
                    return
                if mode == "head_no_cl":
                    self.send_response(200)
                    self.send_header("X-Probe", "ok")
                    self.send_header("Connection", "close")
                    self.end_headers()
                    return
                if mode == "drop_midstream":
                    self.wfile.write(
                        b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n"
                        b"Content-Length: 500\r\nConnection: close\r\n\r\n"
                        b'{"model":"m","response":"partial'
                    )
                    self.wfile.flush()
                    self.close_connection = True
                    return
                if mode == "load":
                    raw = json.dumps({"model": "m", "done": True, "done_reason": "load"}).encode()
                elif mode == "unload":
                    raw = json.dumps({"model": "m", "done": True, "done_reason": "unload"}).encode()
                elif mode == "embed_empty":
                    raw = json.dumps({"model": "e", "embeddings": []}).encode()
                elif mode == "no_counts_real":
                    raw = json.dumps({"model": "m", "done": True}).encode()
                elif mode == "404":
                    raw = json.dumps({"error": "not found"}).encode()
                    self.send_response(404)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(raw)))
                    self.send_header("Connection", "close")
                    self.end_headers()
                    self.wfile.write(raw)
                    return
                else:
                    raw = json.dumps({"model": "m", "prompt_eval_count": 5, "eval_count": 3}).encode()
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(raw)))
                self.send_header("Connection", "close")
                self.end_headers()
                if self.command != "HEAD":
                    self.wfile.write(raw)

            do_GET = do_POST = do_HEAD = handle_any

        self.up = HTTPServer(("127.0.0.1", 0), StubUpstream)
        self.up_thread = threading.Thread(target=self.up.serve_forever, daemon=True)
        self.up_thread.start()
        self.meter.UPSTREAM = "127.0.0.1:%d" % self.up.server_address[1]

        self.proxy = self.meter.Server(("127.0.0.1", 0), self.meter.Proxy)
        self.port = self.proxy.server_address[1]
        self.proxy_thread = threading.Thread(target=self.proxy.serve_forever, daemon=True)
        self.proxy_thread.start()

    def tearDown(self):
        self.proxy.shutdown()
        self.proxy.server_close()
        self.up.shutdown()
        self.up.server_close()
        self.meter.UPSTREAM = self.orig_upstream
        self.meter.MAX_BODY_BYTES = self.orig_max_body
        self.meter.CLIENT_TIMEOUT = self.orig_client_timeout
        self.meter._concurrency = self.orig_conc
        self.meter.USAGE_FILE = self.orig_usage_file
        self.meter.log = self.orig_log

    def wait_idle(self, expected_requests):
        deadline = time.time() + 5.0
        while time.time() < deadline:
            summary = self.meter.usage_summary(60, 6)
            if summary["inflight"] == 0 and summary["total"]["requests"] >= expected_requests:
                return summary
            time.sleep(0.01)
        return self.meter.usage_summary(60, 6)

    # LOC-4: RFC 9112 section 6.3 framing enforcement + lowercase content-length dedup
    def test_loc4_rfc9112_request_framing_and_content_length_strip(self):
        bad_requests = [
            ("te_and_cl", b"POST /api/generate HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\nContent-Length: 2\r\n\r\n0\r\n\r\n", False),
            ("conflicting_cl", b"POST /api/generate HTTP/1.1\r\nHost: x\r\nContent-Length: 2\r\nContent-Length: 5\r\n\r\n{}", False),
            ("negative_cl", b"POST /api/generate HTTP/1.1\r\nHost: x\r\nContent-Length: -5\r\n\r\n", False),
            ("malformed_cl", b"POST /api/generate HTTP/1.1\r\nHost: x\r\nContent-Length: abc\r\n\r\n", False),
            ("truncated_cl", b"POST /api/generate HTTP/1.1\r\nHost: x\r\nContent-Length: 50\r\n\r\nshort", True),
            ("bad_chunk_neg", b"POST /api/generate HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\n\r\n-5\r\n", False),
            ("bad_chunk_hex", b"POST /api/generate HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\n\r\nzzzz\r\n", False),
            ("truncated_chunk", b"POST /api/generate HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\n\r\na\r\nhi", True),
        ]
        for label, req, shut in bad_requests:
            with self.subTest(case=label):
                raw = raw_http("127.0.0.1", self.port, req, shutdown_wr=shut)
                self.assertEqual(parse_raw_status(raw), 400, raw)
        self.assertEqual(self.upstream_hits, [], "rejected requests must never hit upstream")

        # Lowercase content-length must not produce duplicate Content-Length upstream
        req = b'POST /api/generate HTTP/1.1\r\nHost: x\r\ncontent-length: 13\r\n\r\n{"model":"m"}'
        raw = raw_http("127.0.0.1", self.port, req)
        self.assertEqual(parse_raw_status(raw), 200)
        cl_headers = [k for k, _v in self.upstream_headers[-1] if k.lower() == "content-length"]
        self.assertEqual(len(cl_headers), 1, self.upstream_headers[-1])

    # LOC-5: chunked O(N) assembly, 413 body cap, client timeout 408, semaphore 503
    def test_loc5_chunked_assembly_body_cap_timeout_and_concurrency(self):
        chunked = (
            b"POST /api/generate HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\n\r\n"
            b'7\r\n{"model\r\n6\r\n":"m"}\r\n0\r\n\r\n'
        )
        raw = raw_http("127.0.0.1", self.port, chunked)
        self.assertEqual(parse_raw_status(raw), 200)
        self.assertEqual(self.upstream_bodies[-1], b'{"model":"m"}')

        # 413 on Content-Length > MAX_BODY_BYTES and chunked > MAX_BODY_BYTES
        self.meter.MAX_BODY_BYTES = 16
        over_cl = b"POST /api/generate HTTP/1.1\r\nHost: x\r\nContent-Length: 32\r\n\r\n" + b"a" * 32
        self.assertEqual(parse_raw_status(raw_http("127.0.0.1", self.port, over_cl)), 413)
        over_chunk = b"POST /api/generate HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\n\r\n14\r\n" + b"a" * 20 + b"\r\n0\r\n\r\n"
        self.assertEqual(parse_raw_status(raw_http("127.0.0.1", self.port, over_chunk)), 413)
        self.meter.MAX_BODY_BYTES = self.orig_max_body

        # Client timeout returns 408 on stalled body
        self.meter.CLIENT_TIMEOUT = 0.2
        stalled = b"POST /api/generate HTTP/1.1\r\nHost: x\r\nContent-Length: 100\r\n\r\n"
        self.assertEqual(parse_raw_status(raw_http("127.0.0.1", self.port, stalled, timeout=2.0)), 408)
        self.meter.CLIENT_TIMEOUT = self.orig_client_timeout

        # Concurrency semaphore exhaustion returns 503 immediately
        sem = threading.BoundedSemaphore(1)
        sem.acquire()
        self.meter._concurrency = sem
        try:
            raw = raw_http("127.0.0.1", self.port, b"GET /api/version HTTP/1.1\r\nHost: x\r\n\r\n")
            self.assertEqual(parse_raw_status(raw), 503)
        finally:
            sem.release()

    # LOC-7: mid-stream upstream drop catches HTTPException and still meters cleanly
    def test_loc7_midstream_incomplete_read_meters_error_cleanly(self):
        self.upstream_mode = "drop_midstream"
        req = b'POST /api/generate HTTP/1.1\r\nHost: x\r\nContent-Length: 13\r\n\r\n{"model":"m"}'
        raw_http("127.0.0.1", self.port, req)
        summary = self.wait_idle(1)
        self.assertEqual(summary["inflight"], 0)
        self.assertEqual(summary["total"]["requests"], 1)
        self.assertEqual(summary["total"]["errors"], 1)

    # LOC-10: HEAD, 204, 304 emit no chunked framing / no body; no duplicate Date or Server headers
    def test_loc10_no_body_responses_and_no_duplicate_date_or_server(self):
        for mode, expected_status in (("204", 204), ("304", 304)):
            with self.subTest(mode=mode):
                self.upstream_mode = mode
                raw = raw_http("127.0.0.1", self.port, b"GET /api/version HTTP/1.1\r\nHost: x\r\n\r\n")
                self.assertEqual(parse_raw_status(raw), expected_status)
                head, _, body = raw.partition(b"\r\n\r\n")
                self.assertNotIn(b"transfer-encoding", head.lower())
                self.assertEqual(body, b"")

        # HEAD with no upstream Content-Length: no chunked header, empty body
        self.upstream_mode = "head_no_cl"
        raw = raw_http("127.0.0.1", self.port, b"HEAD /api/version HTTP/1.1\r\nHost: x\r\n\r\n")
        self.assertEqual(parse_raw_status(raw), 200)
        head, _, body = raw.partition(b"\r\n\r\n")
        self.assertNotIn(b"transfer-encoding", head.lower())
        self.assertEqual(body, b"")

        # HEAD error response (400): no body bytes
        raw = raw_http("127.0.0.1", self.port,
                       b"HEAD /api/version HTTP/1.1\r\nHost: x\r\nContent-Length: -1\r\n\r\n")
        self.assertEqual(parse_raw_status(raw), 400)
        head, _, body = raw.partition(b"\r\n\r\n")
        self.assertEqual(body, b"")

        # Normal 200: exactly one Date header and one Server header
        self.upstream_mode = "normal"
        raw = raw_http("127.0.0.1", self.port, b"GET /api/version HTTP/1.1\r\nHost: x\r\n\r\n")
        head = raw.partition(b"\r\n\r\n")[0].decode("latin-1")
        header_names = [line.split(":", 1)[0].strip().lower() for line in head.splitlines()[1:] if ":" in line]
        self.assertEqual(header_names.count("date"), 1, head)
        self.assertEqual(header_names.count("server"), 1, head)

    # LOC-13: clean HTTP 200 load/unload/empty-keepalive replies do not increment errors
    def test_loc13_clean_load_and_unload_not_counted_as_errors(self):
        # 1. done_reason == "load"
        self.upstream_mode = "load"
        p1 = json.dumps({"model": "m", "prompt": "", "keep_alive": -1}).encode()
        raw_http("127.0.0.1", self.port,
                 b"POST /api/generate HTTP/1.1\r\nHost: x\r\nContent-Length: %d\r\n\r\n%s" % (len(p1), p1))

        # 2. done_reason == "unload"
        self.upstream_mode = "unload"
        p2 = json.dumps({"model": "m", "prompt": "", "keep_alive": 0}).encode()
        raw_http("127.0.0.1", self.port,
                 b"POST /api/generate HTTP/1.1\r\nHost: x\r\nContent-Length: %d\r\n\r\n%s" % (len(p2), p2))

        # 3. empty-input keep_alive embed warm (no done_reason, no counts)
        self.upstream_mode = "embed_empty"
        p3 = json.dumps({"model": "e", "input": "", "keep_alive": -1}).encode()
        raw_http("127.0.0.1", self.port,
                 b"POST /api/embed HTTP/1.1\r\nHost: x\r\nContent-Length: %d\r\n\r\n%s" % (len(p3), p3))

        summary = self.wait_idle(3)
        self.assertEqual(summary["total"]["requests"], 3)
        self.assertEqual(summary["total"]["errors"], 0)
        self.assertEqual(summary["total"]["prompt"], 0)
        self.assertEqual(summary["total"]["output"], 0)

        # 4. Real non-empty prompt with 200 and missing counts MUST still count as error
        self.upstream_mode = "no_counts_real"
        p4 = json.dumps({"model": "m", "prompt": "hello"}).encode()
        raw_http("127.0.0.1", self.port,
                 b"POST /api/generate HTTP/1.1\r\nHost: x\r\nContent-Length: %d\r\n\r\n%s" % (len(p4), p4))

        # 5. HTTP 404 load MUST still count as error
        self.upstream_mode = "404"
        raw_http("127.0.0.1", self.port,
                 b"POST /api/generate HTTP/1.1\r\nHost: x\r\nContent-Length: %d\r\n\r\n%s" % (len(p1), p1))

        summary = self.wait_idle(5)
        self.assertEqual(summary["total"]["requests"], 5)
        self.assertEqual(summary["total"]["errors"], 2)


class InstallAndUnitsHygieneAuditTests(unittest.TestCase):
    # LOC-9 & LOC-17: nano/install.sh validation, tar-over-ssh staging, and Jetson gating
    def test_loc9_loc17_install_sh_syntax_validation_and_jetson_gating(self):
        script = ROOT / "nano" / "install.sh"
        syntax = subprocess.run(["bash", "-n", str(script)], capture_output=True, text=True)
        self.assertEqual(syntax.returncode, 0, syntax.stderr)

        text = script.read_text(encoding="utf-8")
        self.assertNotIn("scp ", text)
        self.assertNotIn("/tmp/ollama-meter", text)
        self.assertIn("mktemp -d", text)
        self.assertIn("chmod 700", text)
        self.assertIn("/etc/nv_tegra_release", text)

        # Reject hosts starting with '-' (both directly and after '--')
        for bad_args in (["-oProxyCommand=id"], ["--", "-oProxyCommand=id"], ["host with space"]):
            with self.subTest(args=bad_args):
                res = subprocess.run(["bash", str(script), *bad_args], capture_output=True, text=True)
                self.assertEqual(res.returncode, 2)

        # End-to-end execution with stubbed ssh/sudo/systemctl/ss/sleep on PATH
        for jetson_flag in (False, True):
            with self.subTest(jetson_flag=jetson_flag):
                with tempfile.TemporaryDirectory() as tmp:
                    t = Path(tmp)
                    fakebin = t / "bin"
                    fakebin.mkdir()
                    dest_root = t / "root"
                    dest_root.mkdir()
                    log_file = t / "calls.log"

                    # Fake ssh verifies `--` before host and executes remote command locally
                    fake_ssh = fakebin / "ssh"
                    fake_ssh.write_text(
                        "#!/usr/bin/env bash\n"
                        "set -euo pipefail\n"
                        "printf 'SSH_ARGS:%s\\n' \"$*\" >> " + json.dumps(str(log_file)) + "\n"
                        "if [ \"$1\" != \"--\" ]; then echo 'missing --' >&2; exit 99; fi\n"
                        "shift; host=\"$1\"; shift\n"
                        "exec sh -c \"$1\"\n"
                    )
                    fake_ssh.chmod(0o755)

                    # Fake sudo redirects target paths into dest_root and logs sysctl/systemctl calls
                    fake_sudo = fakebin / "sudo"
                    fake_sudo.write_text(
                        "#!/usr/bin/env bash\n"
                        "set -euo pipefail\n"
                        "if [ \"$1\" = \"-n\" ]; then shift; fi\n"
                        "cmd=\"$1\"; shift\n"
                        "printf 'SUDO:%s %s\\n' \"$cmd\" \"$*\" >> " + json.dumps(str(log_file)) + "\n"
                        "root=" + json.dumps(str(dest_root)) + "\n"
                        "if [ \"$cmd\" = \"install\" ]; then\n"
                        "  out=()\n"
                        "  for a in \"$@\"; do\n"
                        "    case \"$a\" in /usr/*|/etc/*) out+=(\"$root$a\") ;; *) out+=(\"$a\") ;; esac\n"
                        "  done\n"
                        "  exec /usr/bin/install \"${out[@]}\"\n"
                        "fi\n"
                        "exit 0\n"
                    )
                    fake_sudo.chmod(0o755)

                    for stub_name in ("systemctl", "ss", "sleep"):
                        p = fakebin / stub_name
                        p.write_text("#!/usr/bin/env bash\nexit 0\n")
                        p.chmod(0o755)

                    env = dict(os.environ, PATH=f"{fakebin}:{os.environ['PATH']}")
                    args = ["bash", str(script)]
                    if jetson_flag:
                        args.append("--jetson")
                    args.append("testbox")
                    res = subprocess.run(args, env=env, capture_output=True, text=True, timeout=15)
                    self.assertEqual(res.returncode, 0, res.stderr)

                    self.assertTrue((dest_root / "usr/local/lib/burnbar/ollama-meter.py").is_file())
                    self.assertTrue((dest_root / "etc/systemd/system/ollama-meter.service").is_file())
                    dropin = (dest_root / "etc/systemd/system/ollama.service.d/zz-burnbar.conf").read_text()
                    self.assertIn("OLLAMA_HOST=127.0.0.1:11435", dropin)
                    sysctl_path = dest_root / "etc/sysctl.d/90-burnbar-ollama.conf"
                    calls = log_file.read_text()
                    if jetson_flag:
                        self.assertIn("OLLAMA_NUM_PARALLEL=1", dropin)
                        self.assertTrue(sysctl_path.is_file())
                        self.assertIn("SUDO:sysctl -q -p", calls)
                    else:
                        self.assertNotIn("OLLAMA_NUM_PARALLEL", dropin)
                        self.assertFalse(sysctl_path.exists())
                        self.assertNotIn("SUDO:sysctl", calls)

    # LOC-22 / PNL-5: systemd unit parity + hardening + public hygiene
    def test_loc22_pnl5_units_and_docs_hardening_and_hygiene(self):
        required_lines = (
            "StateDirectory=ollama-meter",
            "Environment=METER_USAGE_FILE=/var/lib/ollama-meter/usage.jsonl",
            "Environment=METER_KEEP_HOURS=48",
            "PrivateDevices=yes",
            "ProtectKernelTunables=yes",
            "ProtectKernelModules=yes",
            "ProtectControlGroups=yes",
            "RestrictNamespaces=yes",
            "CapabilityBoundingSet=",
            "LockPersonality=yes",
            "NoNewPrivileges=yes",
        )
        for rel in ("nano/ollama-meter.service", "hex/ollama-meter.service"):
            content = (ROOT / rel).read_text(encoding="utf-8")
            for needle in required_lines:
                with self.subTest(unit=rel, directive=needle):
                    self.assertIn(needle, content)
            self.assertNotRegex(content.lower(), r"tailscale\s+(?:serve|funnel)")

        doc = (ROOT / "hex/INSTALL-METER.md").read_text(encoding="utf-8")
        doc_low = doc.lower()
        self.assertNotRegex(doc_low, r"tailscale\s+(?:serve|funnel)")
        self.assertNotRegex(doc_low, r"\bct\s+\d+\b")
        self.assertNotIn("rebuild notes", doc_low)
        self.assertNotIn("~/bin/", doc_low)

        local_tests_src = (ROOT / "tests/test_local_scripts.py").read_text(encoding="utf-8")
        self.assertIn("user@", local_tests_src)

    def test_remote_nvidia_and_amd_telemetry_dispatch(self):
        st = load_script(ROOT / "bin" / "burnbar-local-status", "burnbar_local_status_remote_gpu")

        captured = []

        def fake_run(cmd, input="", **_kwargs):
            captured.append((cmd, input))
            if "nvidia-smi" in input:
                return subprocess.CompletedProcess(
                    cmd, 0,
                    stdout="cpu_ticks 25 100\nnvidia_csv RTX 5070, 84, 9216, 12288, 67, 145.5, 250.0, 2400, 2700, 55\n",
                    stderr="",
                )
            if "amd_gpu" in input:
                return subprocess.CompletedProcess(
                    cmd, 0,
                    stdout="cpu_ticks 12 100\namd_gpu 91\namd_temp 63000\namd_freq 2200000000\namd_power 98500000\namd_cap 120000000\n",
                    stderr="",
                )
            return subprocess.CompletedProcess(cmd, 0, stdout="cpu_ticks 5 100\ngpu_load 500\n", stderr="")

        with mock.patch.object(st, "is_local_host", return_value=False), \
             mock.patch.object(st.subprocess, "run", side_effect=fake_run):
            nv, nv_err = st.telemetry("gpu-box", {"backend": "nvidia"})
            self.assertEqual(nv_err, "")
            self.assertEqual(nv["gpuName"], "RTX 5070")
            self.assertEqual(nv["gpu"], 84.0)
            self.assertEqual(nv["vramUsedMb"], 9216)
            self.assertEqual(nv["powerW"], 145.5)
            self.assertEqual(nv["cpu"], 25.0)

            amd, amd_err = st.telemetry("amd-box", {"backend": "amd"})
            self.assertEqual(amd_err, "")
            self.assertEqual(amd["gpu"], 91.0)
            self.assertEqual(amd["tempC"], 63.0)
            self.assertEqual(amd["clockMhz"], 2200.0)
            self.assertEqual(amd["powerW"], 98.5)
            self.assertEqual(amd["powerLimitW"], 120.0)
            self.assertEqual(amd["cpu"], 12.0)

            teg, teg_err = st.telemetry("jetson-box", {"backend": "tegra"})
            self.assertEqual(teg_err, "")
            self.assertEqual(teg["gpu"], 50.0)


if __name__ == "__main__":
    unittest.main()

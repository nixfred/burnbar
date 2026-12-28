"""OpenCode Go local token burn from ~/.local/share/opencode/opencode.db.

Covers:
- OpenCode v2 (`session_message`) schema, `model.id`, `providerID == 'opencode-go'` filtering
- v1 (`message`) fallback when `session_message` is absent/empty, ignoring v1 `tokens.total`
- v1/v2 migrated overlap safety (no double-counting when both tables hold the same message IDs)
- Burn Bar split math: reasoning folded into output, cache.read excluded from burned total
- WAL-mode read-only visibility without checkpointing + DB/WAL mtime cache fast path
- Lock/busy resilience (retains prior cached points rather than falling back to immutable=1)
- Symlink refusal and malformed/bool/negative/overflow token rejection
- Privacy/secret sentinels: $.content, `part`, and `credential` never leak to outputs or caches
- End-to-end `--independent` (decoupled local scan + quota jobs) and `--emit` remote source
"""
import ast
import json
import os
import sqlite3
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
COLLECT = REPO / "bin" / "burnbar-collect"
SRC = COLLECT.read_text()


def make_v2_db(path, wal=True):
    path.parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(str(path))
    if wal:
        conn.execute("PRAGMA journal_mode=WAL")
    conn.execute("""
        CREATE TABLE session_message (
            id TEXT PRIMARY KEY,
            session_id TEXT NOT NULL,
            type TEXT NOT NULL,
            seq INTEGER NOT NULL,
            time_created INTEGER NOT NULL,
            time_updated INTEGER NOT NULL,
            data TEXT NOT NULL
        )
    """)
    conn.execute("CREATE INDEX session_message_time_created_idx ON session_message(time_created)")
    conn.execute("CREATE TABLE part (id TEXT PRIMARY KEY, message_id TEXT, data TEXT)")
    conn.execute("CREATE TABLE credential (id TEXT PRIMARY KEY, secret TEXT)")
    conn.commit()
    return conn


def make_v1_table(conn):
    conn.execute("""
        CREATE TABLE message (
            id TEXT PRIMARY KEY,
            session_id TEXT NOT NULL,
            time_created INTEGER NOT NULL,
            time_updated INTEGER NOT NULL,
            data TEXT NOT NULL
        )
    """)
    conn.commit()


def load_opencode_scan(db_path, now_ms):
    tree = ast.parse(SRC)
    want_fn = {"count", "_opencode_db_sig", "_clean_oc_text", "_prune_opencode_rows", "_query_opencode_db", "scan_opencode"}
    want_cls = {"Agent"}
    want_const = {"MAX_TOKENS", "PRUNE_MS", "FUTURE_SLACK_MS", "OPENCODE_CACHE_KEY"}
    body = [
        n for n in tree.body
        if isinstance(n, (ast.Import, ast.ImportFrom))
        or (isinstance(n, ast.FunctionDef) and n.name in want_fn)
        or (isinstance(n, ast.ClassDef) and n.name in want_cls)
        or (isinstance(n, ast.Assign) and getattr(n.targets[0], "id", "") in want_const)
    ]
    ns = {}
    exec(compile(ast.Module(body=body, type_ignores=[]), "<opencode_local>", "exec"), ns)
    ns["OPENCODE_DB_FILE"] = db_path
    ns["now_ms"] = now_ms
    ns["latest_ok"] = now_ms + ns["FUTURE_SLACK_MS"]
    ns["t5"] = now_ms - 5 * 60_000
    ns["t60"] = now_ms - 60 * 60_000
    ns["buckets"] = [{"t": now_ms - 3600_000, "opencode": 0}]
    ns["bucket_for"] = lambda ts: ns["buckets"][0]
    ns["in_window"] = lambda ts: (now_ms - 300 * 60_000) <= ts <= ns["latest_ok"]
    ns["cache"] = {}
    ns["next_cache"] = {}
    ns["opencode"] = ns["Agent"]("opencode")
    ns["opencode_seen"] = False
    ns["emit_note"] = lambda lane, pt, f: None
    ns["source_points"] = lambda lane: []
    return ns


class OpenCodeLocalTokenTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.home = self.root / "home"
        self.state = self.root / "state"
        self.data = self.home / ".local" / "share"
        self.db_path = self.data / "opencode" / "opencode.db"
        self.home.mkdir()
        self.state.mkdir()
        self.now_ms = int(time.time() * 1000)

    def _run_collect(self, *extra_args):
        env = {
            "HOME": str(self.home),
            "XDG_STATE_HOME": str(self.state),
            "XDG_CACHE_HOME": str(self.root / "cache"),
            "XDG_DATA_HOME": str(self.data),
            "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
        }
        return subprocess.run(
            [sys.executable, str(COLLECT), *extra_args],
            env=env, capture_output=True, text=True, timeout=20,
        )

    def test_v2_wal_extraction_filters_opencode_go_folds_reasoning_and_protects_privacy(self):
        conn = make_v2_db(self.db_path, wal=True)
        t1 = self.now_ms - 120_000
        t2 = self.now_ms - 60_000
        prompt_sentinel = "SECRET-INLINE-CONTENT-SENTINEL-111"
        part_sentinel = "SECRET-PART-TABLE-SENTINEL-222"
        cred_sentinel = "SECRET-CREDENTIAL-TABLE-SENTINEL-333"

        # Valid opencode-go assistant turn (session 1) with reasoning + cache read + inline content
        conn.execute(
            "INSERT INTO session_message VALUES (?,?,?,?,?,?,?)",
            ("msg_go_1", "ses_alpha", "assistant", 1, t1 - 5000, t1, json.dumps({
                "content": prompt_sentinel,
                "model": {"providerID": "opencode-go", "id": "deepseek-v4-pro"},
                "time": {"created": t1 - 5000, "completed": t1},
                "tokens": {"input": 1000, "output": 200, "reasoning": 50, "cache": {"write": 300, "read": 90000}},
                "finish": "stop",
            })),
        )
        # Valid opencode-go assistant turn (session 2)
        conn.execute(
            "INSERT INTO session_message VALUES (?,?,?,?,?,?,?)",
            ("msg_go_2", "ses_beta", "assistant", 1, t2 - 2000, t2, json.dumps({
                "model": {"providerID": "opencode-go", "id": "deepseek-v4.1-flash"},
                "time": {"created": t2 - 2000, "completed": t2},
                "tokens": {"input": 400, "output": 100, "reasoning": 0, "cache": {"write": 0, "read": 5000}},
                "finish": "stop",
            })),
        )
        # Non-Go free opencode model -> must be excluded
        conn.execute(
            "INSERT INTO session_message VALUES (?,?,?,?,?,?,?)",
            ("msg_free_1", "ses_gamma", "assistant", 1, t2, t2, json.dumps({
                "model": {"providerID": "opencode", "id": "big-pickle"},
                "tokens": {"input": 99999, "output": 9999, "reasoning": 0, "cache": {"write": 0, "read": 0}},
            })),
        )
        # User turn & errored turn (0 tokens) -> must be excluded
        conn.execute(
            "INSERT INTO session_message VALUES (?,?,?,?,?,?,?)",
            ("msg_user_1", "ses_alpha", "user", 0, t1 - 6000, t1 - 6000, json.dumps({
                "content": prompt_sentinel,
                "model": {"providerID": "opencode-go", "id": "deepseek-v4-pro"},
            })),
        )
        conn.execute(
            "INSERT INTO session_message VALUES (?,?,?,?,?,?,?)",
            ("msg_err_1", "ses_alpha", "assistant", 2, t2, t2, json.dumps({
                "content": prompt_sentinel,
                "model": {"providerID": "opencode-go", "id": "deepseek-v4-pro"},
                "finish": "error",
            })),
        )
        # Malformed tokens (bool, negative, string) -> skipped safely
        conn.execute(
            "INSERT INTO session_message VALUES (?,?,?,?,?,?,?)",
            ("msg_bad_1", "ses_alpha", "assistant", 3, t2, t2, json.dumps({
                "model": {"providerID": "opencode-go", "id": "deepseek-v4-pro"},
                "tokens": {"input": True, "output": 10},
            })),
        )
        conn.execute(
            "INSERT INTO session_message VALUES (?,?,?,?,?,?,?)",
            ("msg_bad_2", "ses_alpha", "assistant", 4, t2, t2, json.dumps({
                "model": {"providerID": "opencode-go", "id": "deepseek-v4-pro"},
                "tokens": {"input": -5, "output": 10},
            })),
        )
        conn.execute("INSERT INTO part VALUES (?,?,?)", ("p1", "msg_go_1", part_sentinel))
        conn.execute("INSERT INTO credential VALUES (?,?)", ("c1", cred_sentinel))
        # Commit in WAL without checkpointing so uncheckpointed WAL visibility is tested
        conn.commit()
        self.addCleanup(conn.close)

        # Also seed cached quota to verify decoupled local scan + quota merge under --independent
        out_dir = self.state / "omarchy" / "burnbar"
        out_dir.mkdir(parents=True)
        (out_dir / "opencode-usage.json").write_text(json.dumps({
            "limits": [{"label": "Weekly (7-day)", "percent": 0.25, "resetsAt": "2027-01-01T00:00:00.000Z"}],
            "measuredAt": self.now_ms,
        }))

        res = self._run_collect("--no-local", "--independent", "--print")
        self.assertEqual(res.returncode, 0, res.stderr)
        payload = json.loads(res.stdout)
        self.assertTrue(payload["presence"]["opencode"])
        oc = payload["opencode"]
        # Burned = (1000 + 300 + 200 + 50) + (400 + 0 + 100 + 0) = 1550 + 500 = 2050
        self.assertEqual(oc["total"], 2050)
        self.assertEqual(oc["turns"], 2)
        self.assertEqual(oc["sessions"], 2)
        self.assertEqual(oc["split"], {"input": 1400, "cacheWrite": 300, "output": 350, "cacheRead": 95000})
        self.assertEqual(oc["byModel"], {"deepseek-v4-pro": 1550, "deepseek-v4.1-flash": 500})
        self.assertEqual(sum(b["opencode"] for b in payload["buckets"]), 2050)
        # Quota from opencode_quota job merged cleanly alongside local tokens
        self.assertEqual(len(oc["limits"]), 1)
        self.assertAlmostEqual(oc["limits"][0]["percent"], 0.25)

        # Privacy sentinels must never appear in stdout, stderr, or any state file
        for secret in (prompt_sentinel, part_sentinel, cred_sentinel):
            self.assertNotIn(secret, res.stdout)
            self.assertNotIn(secret, res.stderr)
            for p in out_dir.rglob("*"):
                if p.is_file():
                    self.assertNotIn(secret, p.read_text(errors="replace"), f"leaked into {p.name}")

        # Verify --emit includes opencode points with hashed session key (never raw session_id or content)
        emit_res = self._run_collect("--emit")
        self.assertEqual(emit_res.returncode, 0, emit_res.stderr)
        emitted = json.loads(emit_res.stdout)
        self.assertTrue(emitted["presence"]["opencode"])
        self.assertEqual(len(emitted["lanes"]["opencode"]), 2)
        for s_hash, pt in emitted["lanes"]["opencode"]:
            self.assertEqual(len(s_hash), 16)
            self.assertNotIn("ses_alpha", s_hash)
            self.assertNotIn("ses_beta", s_hash)
        for secret in (prompt_sentinel, part_sentinel, cred_sentinel):
            self.assertNotIn(secret, emit_res.stdout)

    def test_v1_v2_migrated_overlap_does_not_double_count(self):
        conn = make_v2_db(self.db_path, wal=False)
        make_v1_table(conn)
        t1 = self.now_ms - 60_000
        # Same message ID present in BOTH v1 `message` and v2 `session_message`
        conn.execute(
            "INSERT INTO session_message VALUES (?,?,?,?,?,?,?)",
            ("msg_shared", "ses_1", "assistant", 1, t1, t1, json.dumps({
                "model": {"providerID": "opencode-go", "id": "deepseek-v4-pro"},
                "tokens": {"input": 500, "output": 100, "reasoning": 0, "cache": {"write": 0, "read": 1000}},
            })),
        )
        conn.execute(
            "INSERT INTO message VALUES (?,?,?,?,?)",
            ("msg_shared", "ses_1", t1, t1, json.dumps({
                "role": "assistant", "providerID": "opencode-go", "modelID": "deepseek-v4-pro",
                "tokens": {"total": 1600, "input": 500, "output": 100, "reasoning": 0, "cache": {"write": 0, "read": 1000}},
            })),
        )
        conn.commit()
        conn.close()

        ns = load_opencode_scan(self.db_path, self.now_ms)
        ns["scan_opencode"]()
        self.assertEqual(ns["opencode"].total, 600, "migrated v1+v2 row must be counted once, not doubled")
        self.assertEqual(ns["opencode"].turns, 1)

    def test_v1_fallback_works_when_session_message_absent_and_ignores_tokens_total(self):
        self.db_path.parent.mkdir(parents=True, exist_ok=True)
        conn = sqlite3.connect(str(self.db_path))
        make_v1_table(conn)
        t1 = self.now_ms - 60_000
        conn.execute(
            "INSERT INTO message VALUES (?,?,?,?,?)",
            ("msg_v1_only", "ses_old", t1, t1, json.dumps({
                "role": "assistant", "providerID": "opencode-go", "modelID": "glm-5",
                "tokens": {"total": 400500, "input": 300, "output": 150, "reasoning": 50, "cache": {"write": 0, "read": 400000}},
            })),
        )
        conn.commit()
        conn.close()

        ns = load_opencode_scan(self.db_path, self.now_ms)
        ns["scan_opencode"]()
        self.assertEqual(ns["opencode"].total, 500, "must sum input+cacheWrite+output+reasoning and ignore v1 tokens.total")
        self.assertEqual(ns["opencode"].split["cacheRead"], 400000)
        self.assertEqual(ns["opencode"].by_model, {"glm-5": 500})

    def test_cache_hit_skips_sqlite_and_busy_lock_retains_cached_points(self):
        conn = make_v2_db(self.db_path, wal=True)
        t1 = self.now_ms - 60_000
        conn.execute(
            "INSERT INTO session_message VALUES (?,?,?,?,?,?,?)",
            ("msg_1", "ses_1", "assistant", 1, t1, t1, json.dumps({
                "model": {"providerID": "opencode-go", "id": "deepseek-v4-pro"},
                "tokens": {"input": 700, "output": 300, "reasoning": 0, "cache": {"write": 0, "read": 0}},
            })),
        )
        conn.commit()
        self.addCleanup(conn.close)

        # First scan populates next_cache
        ns = load_opencode_scan(self.db_path, self.now_ms)
        ns["scan_opencode"]()
        self.assertEqual(ns["opencode"].total, 1000)
        saved_cache = dict(ns["next_cache"])

        # Second scan with unchanged DB + WAL hits cache without calling _query_opencode_db
        ns2 = load_opencode_scan(self.db_path, self.now_ms)
        ns2["cache"] = saved_cache
        calls = []
        ns2["_query_opencode_db"] = lambda p: calls.append(p) or []
        ns2["scan_opencode"]()
        self.assertEqual(calls, [], "unchanged DB+WAL must skip SQLite completely")
        self.assertEqual(ns2["opencode"].total, 1000)

        # Simulated lock/busy error on DB change retains previous cached points (never blanks strip)
        ns3 = load_opencode_scan(self.db_path, self.now_ms)
        stale_sig_cache = {ns3["OPENCODE_CACHE_KEY"]: dict(saved_cache[ns3["OPENCODE_CACHE_KEY"]], sig=[0, 0, 0, 0, 0, 0])}
        ns3["cache"] = stale_sig_cache
        ns3["_query_opencode_db"] = lambda p: None  # simulates sqlite3.OperationalError: database is locked
        ns3["scan_opencode"]()
        self.assertEqual(ns3["opencode"].total, 1000, "busy/locked DB must keep prior cached points")

    def test_symlink_db_is_refused(self):
        real_db = self.root / "real.db"
        conn = make_v2_db(real_db, wal=False)
        conn.close()
        self.db_path.parent.mkdir(parents=True, exist_ok=True)
        self.db_path.symlink_to(real_db)

        ns = load_opencode_scan(self.db_path, self.now_ms)
        self.assertIsNone(ns["_opencode_db_sig"](self.db_path))
        ns["scan_opencode"]()
        self.assertEqual(ns["opencode"].total, 0)
        self.assertFalse(ns["opencode_seen"])

    def test_delayed_local_scan_does_not_clobber_fresh_opencode_quota(self):
        tree = ast.parse(SRC)
        want_fn = {"assemble"}
        want_cls = {"Agent"}
        body = [
            n for n in tree.body
            if isinstance(n, (ast.Import, ast.ImportFrom))
            or (isinstance(n, ast.FunctionDef) and n.name in want_fn)
            or (isinstance(n, ast.ClassDef) and n.name in want_cls)
        ]
        ns = {}
        exec(compile(ast.Module(body=body, type_ignores=[]), "<assemble>", "exec"), ns)
        ns["now_ms"] = self.now_ms
        ns["WINDOW_MIN"] = 300
        ns["BUCKET_MS"] = 15 * 60_000
        ns["BUCKETS"] = 1
        ns["buckets"] = [{"t": self.now_ms, "claude": 0, "codex": 0, "grok": 0, "kimi": 0,
                          "zcode": 0, "agy": 0, "opencode": 0, "local": 0, "hex": 0, "hexGb": 0}]
        ns["READERS"] = {k: (lambda: ("", "")) for k in ("claude", "codex", "grok", "kimi", "zcode", "agy", "opencode")}
        ns["JOBS"] = {k: None for k in ("claude", "codex", "grok", "kimi", "zcode", "agy", "opencode", "opencode_quota", "local", "box")}
        ns["sources_state"] = {}

        base_results = {
            "claude": {"claude": ns["Agent"]("claude").payload(), "kimi": ns["Agent"]("kimi").payload(), "presence": {}},
            "codex": {"codex": ns["Agent"]("codex").payload(), "presence": {}},
            "grok": {"grok": ns["Agent"]("grok").payload(), "presence": {}},
            "kimi": {"quota": {}, "configured": False},
            "zcode": {"zcode": ns["Agent"]("zcode").payload(), "presence": {}},
            "agy": {"agy": ns["Agent"]("agy").payload(), "presence": {}},
            "local": {"local": ns["Agent"]("local").payload(), "hex": ns["Agent"]("hex").payload()},
            "box": {},
        }
        fresh_limits = [{"label": "Weekly (7-day)", "percent": 0.42, "resetsAt": "2027-01-01T00:00:00Z"}]
        stale_prev = {
            "presence": {"opencode": True},
            "opencode": {"limits": [{"label": "Weekly (7-day)", "percent": 0.10, "resetsAt": ""}],
                         "limitsMeasuredAt": self.now_ms - 600_000, "limitsLive": True},
        }

        # Local SQLite scan delayed while decoupled quota succeeded: fresh quota stays intact.
        res_scan_delayed = dict(base_results, opencode_quota={
            "quota": {"limits": fresh_limits, "limitsMeasuredAt": self.now_ms, "limitsLive": True, "limitsStatus": ""},
            "configured": True,
        })
        out = ns["assemble"](res_scan_delayed, stale_prev)
        self.assertNotIn("opencode", out["delayed"])
        self.assertTrue(out["presence"]["opencode"])
        self.assertEqual(out["opencode"]["limits"], fresh_limits)
        self.assertEqual(out["opencode"]["limitsMeasuredAt"], self.now_ms)
        self.assertEqual(out["opencode"]["limitsStatus"], "")

        # Quota job delayed while local scan succeeded: quota falls back to previous and marks delayed.
        res_quota_delayed = dict(base_results, opencode={
            "opencode": ns["Agent"]("opencode").payload(),
            "presence": {"opencode": True},
        })
        out2 = ns["assemble"](res_quota_delayed, stale_prev)
        self.assertIn("opencode", out2["delayed"])
        self.assertEqual(out2["opencode"]["limits"], stale_prev["opencode"]["limits"])
        self.assertEqual(out2["opencode"]["limitsStatus"], "Delayed, retrying")


if __name__ == "__main__":
    unittest.main()

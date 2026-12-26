"""Google Antigravity (agy) transcript, quota, tier, and account tests."""
import datetime
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
NOW_MS = 1_795_862_000_000


class AgyTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.home = self.root / "home"
        self.state = self.root / "state"
        self.cache = self.root / "cache"
        self.agy_dir = self.home / ".gemini" / "antigravity-cli"
        self.usage_dir = self.state / "omarchy" / "agents" / "usage"
        self.usage_dir.mkdir(parents=True)
        self.now_iso = datetime.datetime.fromtimestamp(
            NOW_MS / 1000, datetime.timezone.utc
        ).strftime("%Y-%m-%dT%H:%M:%SZ")
        self.env = dict(
            os.environ,
            HOME=str(self.home),
            AGY_DIR=str(self.agy_dir),
            GROK_HOME=str(self.home / ".grok"),
            XDG_STATE_HOME=str(self.state),
            XDG_CACHE_HOME=str(self.cache),
            XDG_DATA_HOME=str(self.home / ".local" / "share"),
            BURNBAR_NOW_MS=str(NOW_MS),
        )
        self.env.pop("KIMI_API_KEY", None)
        self.env.pop("OPENCODE_GO_API_KEY", None)

    def write_transcript(self, conv_id, rows, name="transcript.jsonl"):
        p = self.agy_dir / "brain" / conv_id / ".system_generated" / "logs" / name
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text("".join(json.dumps(r) + "\n" for r in rows))
        return p

    def collect(self, now=NOW_MS):
        env = dict(self.env, BURNBAR_NOW_MS=str(now))
        run = subprocess.run(
            [sys.executable, str(REPO / "bin" / "burnbar-collect"),
             "--no-local", "--window", "360", "--buckets", "12", "--print"],
            env=env, capture_output=True, text=True, check=True, timeout=30,
        )
        return json.loads(run.stdout)

    def test_top_level_and_nested_usage_and_model_carry_forward(self):
        self.write_transcript("conv-1", [
            {"step_index": 0, "source": "USER_EXPLICIT", "type": "USER_INPUT",
             "created_at": self.now_iso,
             "content": "The user changed setting `Model Selection` from None to Gemini 4 Neon (High)."},
            {"step_index": 1, "source": "MODEL", "type": "PLANNER_RESPONSE",
             "created_at": self.now_iso, "model": "gemini-4-neon-high",
             "input_tokens": 1000, "cache_read_tokens": 5000, "output_tokens": 200},
            # No explicit model on step 2: inherits from state
            {"step_index": 2, "source": "MODEL", "type": "PLANNER_RESPONSE",
             "created_at": self.now_iso,
             "input_tokens": 300, "cache_write_tokens": 50, "cache_read_tokens": 2000, "output_tokens": 100},
            # Malformed records are skipped without failing collection
            {"step_index": 3, "created_at": self.now_iso, "input_tokens": -10, "output_tokens": 5},
            {"step_index": 4, "created_at": self.now_iso, "input_tokens": True, "output_tokens": 5},
            {"step_index": 5, "created_at": self.now_iso, "input_tokens": "bad", "output_tokens": 5},
        ])
        # Second conversation with legacy nested usage shape + transcript_full.jsonl ignored
        self.write_transcript("conv-2", [
            {"step_index": 1, "created_at": self.now_iso, "model": "gemini-3-pro",
             "usage": {"prompt_token_count": 800, "cached_content_token_count": 300,
                       "candidates_token_count": 90, "thoughts_token_count": 10}},
        ])
        self.write_transcript("conv-2", [
            {"step_index": 1, "created_at": self.now_iso, "model": "gemini-3-pro",
             "input_tokens": 999999, "output_tokens": 999999},
        ], name="transcript_full.jsonl")

        d = self.collect()
        ag = d["agy"]
        self.assertTrue(d["presence"]["agy"])
        # conv-1: (1000+200) + (300+50+100) = 1650; conv-2: (800-300) + (90+10) = 600 => 2250
        self.assertEqual(ag["total"], 2250)
        self.assertEqual(ag["turns"], 3)
        self.assertEqual(ag["sessions"], 2)
        self.assertEqual(ag["split"], {"input": 1800, "cacheWrite": 50, "output": 400, "cacheRead": 7300})
        self.assertEqual(ag["byModel"], {"gemini-4-neon-high": 1650, "gemini-3-pro": 600})
        self.assertTrue(all("agy" in b for b in d["buckets"]))
        self.assertEqual(sum(b["agy"] for b in d["buckets"]), 2250)

    def test_dedupes_repeated_step_index_and_picks_up_appends(self):
        p = self.write_transcript("conv-dedupe", [
            {"step_index": 1, "created_at": self.now_iso, "model": "gemini-4-neon-high",
             "input_tokens": 100, "output_tokens": 10},
            {"step_index": 1, "created_at": self.now_iso, "model": "gemini-4-neon-high",
             "input_tokens": 100, "output_tokens": 80},
        ])
        self.assertEqual(self.collect()["agy"]["total"], 180)
        with p.open("a") as fh:
            fh.write(json.dumps({
                "step_index": 2, "created_at": self.now_iso, "model": "gemini-4-neon-high",
                "input_tokens": 50, "output_tokens": 20,
            }) + "\n")
        d = self.collect()
        self.assertEqual(d["agy"]["total"], 250)
        self.assertEqual(d["agy"]["turns"], 2)

    def test_limits_tier_account_and_presence_from_usage_record(self):
        reset_iso = datetime.datetime.fromtimestamp(
            (NOW_MS + 4 * 3600_000) / 1000, datetime.timezone.utc
        ).isoformat()
        (self.usage_dir / "agy.json").write_text(json.dumps({
            "schemaVersion": 1,
            "id": "agy",
            "ready": True,
            "tierLabel": "Ultra",
            "accountName": "user@example.com",
            "updatedAt": self.now_iso,
            "limitsFetchedAt": NOW_MS - 5000,
            "limits": [
                {"label": "Session (5-hour)", "title": "Session",
                 "percent": 0.12, "resetsAt": reset_iso}
            ],
            "usageStatusText": "",
            "authHelpText": "",
        }))
        d = self.collect()
        self.assertTrue(d["presence"]["agy"])
        ag = d["agy"]
        self.assertEqual(ag["planTier"], "Ultra")
        self.assertEqual(ag["accountLabel"], "user@example.com")
        self.assertEqual(ag["limitsMeasuredAt"], NOW_MS - 5000)
        self.assertTrue(ag["limitsLive"])
        self.assertFalse(ag["limitsInfo"])
        self.assertEqual(len(ag["limits"]), 1)
        self.assertAlmostEqual(ag["limits"][0]["percent"], 0.12)
        self.assertGreater(ag["limits"][0]["pace"]["windowMs"], 0)

    def test_paused_open_window_becomes_snapshot_until_reset(self):
        reset_iso = datetime.datetime.fromtimestamp(
            (NOW_MS + 2 * 3600_000) / 1000, datetime.timezone.utc
        ).isoformat()
        help_msg = "The Antigravity access token `agy` keeps has lapsed — showing the last known limits."
        (self.usage_dir / "agy.json").write_text(json.dumps({
            "schemaVersion": 1,
            "id": "agy",
            "ready": True,
            "tierLabel": "Ultra",
            "accountName": "user@example.com",
            "updatedAt": self.now_iso,
            "limitsStale": True,
            "limitsFetchedAt": NOW_MS - 3 * 3600_000,
            "limits": [
                {"label": "Session (5-hour)", "title": "Session",
                 "percent": 0.03, "resetsAt": reset_iso}
            ],
            "usageStatusText": "Limits paused",
            "authHelpText": help_msg,
        }))
        ag = self.collect()["agy"]
        self.assertFalse(ag["limitsLive"])
        self.assertTrue(ag["limitsInfo"])
        self.assertEqual(ag["limitsStatus"], "Limits paused")
        self.assertEqual(ag["limitsHelp"], help_msg)
        self.assertGreater(ag["limits"][0]["pace"]["windowMs"], 0)
        self.assertEqual(ag["limits"][0]["pace"]["ratePerHour"], -1)

    def test_paused_expired_or_undated_or_refused_stays_live_and_withheld(self):
        help_msg = "Start `agy` to refresh it."
        past_iso = datetime.datetime.fromtimestamp(
            (NOW_MS - 60_000) / 1000, datetime.timezone.utc
        ).isoformat()
        future_iso = datetime.datetime.fromtimestamp(
            (NOW_MS + 2 * 3600_000) / 1000, datetime.timezone.utc
        ).isoformat()
        cases = [
            # Window already reset
            ("Limits paused", past_iso),
            # Untouched/undated window from an earlier paused cache
            ("Limits paused", ""),
            # Credentials actively refused (even with a future reset cached)
            ("Sign-in expired", future_iso),
        ]
        for status, resets in cases:
            (self.usage_dir / "agy.json").write_text(json.dumps({
                "schemaVersion": 1,
                "id": "agy",
                "ready": True,
                "tierLabel": "Ultra",
                "updatedAt": self.now_iso,
                "limitsStale": True,
                "limitsFetchedAt": NOW_MS - 3 * 3600_000,
                "limits": [
                    {"label": "Session (5-hour)", "title": "Session",
                     "percent": 0.03, "resetsAt": resets}
                ],
                "usageStatusText": status,
                "authHelpText": help_msg,
            }))
            ag = self.collect()["agy"]
            self.assertTrue(ag["limitsLive"], f"expected live=True for {status}/{resets}")
            self.assertFalse(ag["limitsInfo"], f"expected info=False for {status}/{resets}")
            self.assertEqual(ag["limitsHelp"], help_msg)

    def test_absent_when_no_transcripts_and_no_usage_record(self):
        d = self.collect()
        self.assertFalse(d["presence"]["agy"])
        self.assertEqual(d["agy"]["total"], 0)
        self.assertEqual(d["agy"]["planTier"], "")
        self.assertEqual(d["agy"]["accountLabel"], "")


if __name__ == "__main__":
    unittest.main()

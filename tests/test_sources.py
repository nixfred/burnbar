"""Other machines (--source): the same accounts used from more than one box.

The agents run where the work is (a server driven over ssh, say) while the
bar runs on the laptop. Transcripts exist only where the agent ran, so each
source runs the collector with --emit and answers with token counts.

ssh is replaced by a stand-in on PATH that runs the remote command locally
with the source machine's HOME, so the real stdin-pipe path is exercised
without a network.
"""
import json
import os
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
COLLECT = REPO / "bin" / "burnbar-collect"

FAKE_SSH = """#!/bin/sh
# Stand-in for ssh: skip options, take the host, run the rest locally as that host.
while [ $# -gt 0 ]; do
  case "$1" in
    -o) shift 2 ;;
    --) shift; break ;;
    *) break ;;
  esac
done
host="$1"; shift
echo "$host" >> "$FAKE_SSH_LOG"
case "$host" in
  down) echo "ssh: connect to host down port 22: Connection refused" >&2; exit 255 ;;
esac
HOME="$FAKE_SSH_ROOT/$host" XDG_STATE_HOME="$FAKE_SSH_ROOT/$host/.state" XDG_DATA_HOME="$FAKE_SSH_ROOT/$host/.local/share" exec sh -c "$*"
"""


def claude_turn(ts_ms, mid, output_tokens, model="claude-opus-5"):
    return json.dumps({
        "timestamp": time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime(ts_ms / 1000)) + ".000Z",
        "message": {"id": mid, "model": model,
                    "usage": {"input_tokens": 10, "cache_creation_input_tokens": 0,
                              "output_tokens": output_tokens, "cache_read_input_tokens": 0}},
    })


def codex_event(ts_ms, total_in, total_out):
    return json.dumps({
        "timestamp": time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime(ts_ms / 1000)) + ".000Z",
        "type": "event_msg",
        "payload": {"type": "token_count", "info": {
            "total_token_usage": {"input_tokens": total_in, "cached_input_tokens": 0, "output_tokens": total_out},
            "last_token_usage": {"input_tokens": total_in, "cached_input_tokens": 0, "output_tokens": total_out}}},
    })


class SourcesTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.bin = self.tmp / "bin"
        self.bin.mkdir()
        ssh = self.bin / "ssh"
        ssh.write_text(FAKE_SSH)
        ssh.chmod(ssh.stat().st_mode | stat.S_IXUSR)
        self.machines = self.tmp / "machines"
        self.log = self.tmp / "ssh.log"
        self.log.write_text("")
        self.now = int(time.time() * 1000)

    def home(self, name):
        return self.machines / name

    def write_claude(self, machine, lines, session="s.jsonl"):
        proj = self.home(machine) / ".claude" / "projects" / "secret-project-name"
        proj.mkdir(parents=True, exist_ok=True)
        (proj / session).write_text("\n".join(lines) + "\n")

    def write_codex(self, machine, lines):
        day = self.home(machine) / ".codex" / "sessions" / "2026" / "12" / "12"
        day.mkdir(parents=True, exist_ok=True)
        (day / "rollout-x.jsonl").write_text("\n".join(lines) + "\n")

    def write_grok_ledger(self, machine, turns, session="sess-1"):
        d = self.home(machine) / ".grok" / "agent-host" / "sessions" / session
        d.mkdir(parents=True, exist_ok=True)
        (d / "usage.json").write_text(json.dumps({"sessionId": session, "turns": turns}))

    def grok_turn(self, ago_ms, tid, **kw):
        stamp = time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime((self.now - ago_ms) / 1000))
        return dict({"turnId": tid, "endedAt": stamp + ".103668656+00:00",
                     "inputTokens": 1000, "cachedReadTokens": 700, "cacheCreationTokens": 0,
                     "outputTokens": 50, "reasoningTokens": 40, "totalTokens": 1050,
                     "primaryModelId": "grok-4.7"}, **kw)

    def env(self, machine="laptop"):
        env = dict(os.environ,
                   HOME=str(self.home(machine)),
                   XDG_STATE_HOME=str(self.home(machine) / ".state"),
                   XDG_CACHE_HOME=str(self.home(machine) / ".cache"),
                   XDG_DATA_HOME=str(self.home(machine) / ".local" / "share"),
                   PATH=str(self.bin) + os.pathsep + os.environ.get("PATH", ""),
                   FAKE_SSH_ROOT=str(self.machines),
                   FAKE_SSH_LOG=str(self.log),
                   PYTHON=sys.executable)
        env.pop("KIMI_API_KEY", None)
        env.pop("OPENCODE_GO_API_KEY", None)
        env.pop("BURNBAR_SOURCES", None)
        self.home(machine).mkdir(parents=True, exist_ok=True)
        return env

    def collect(self, *sources, env_extra=None):
        args = [sys.executable, str(COLLECT), "--no-local"]
        for s in sources:
            args += ["--source", s]
        env = self.env()
        env.update(env_extra or {})
        subprocess.run(args, env=env, check=True, timeout=120,
                       stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
        return json.loads((self.home("laptop") / ".state" / "omarchy" / "burnbar" / "history.json").read_text())

    def emit(self, machine):
        run = subprocess.run([sys.executable, "-", "--emit"], input=COLLECT.read_bytes(),
                             env=self.env(machine), capture_output=True, timeout=60, check=True)
        return json.loads(run.stdout)

    # ── emit ────────────────────────────────────────────────────────────────
    def test_emit_carries_counts_and_never_a_path(self):
        self.write_claude("server", [claude_turn(self.now - 60_000, "msg_a", 100)])
        out = self.emit("server")
        self.assertEqual(out["v"], 1)
        self.assertTrue(out["presence"]["claude"])
        rows = out["lanes"]["claude"]
        self.assertEqual(len(rows), 1)
        key, pt = rows[0]
        self.assertEqual(pt[1], 110)
        self.assertEqual(pt[2], "msg_a")
        self.assertNotIn("secret-project-name", json.dumps(out), "a path would name the project")
        self.assertRegex(key, r"^[0-9a-f]{16}$")

    def test_emit_writes_no_history_and_keeps_its_own_state(self):
        self.write_claude("server", [claude_turn(self.now - 60_000, "msg_a", 100)])
        self.emit("server")
        state = self.home("server") / ".state"
        self.assertFalse((state / "omarchy" / "burnbar" / "history.json").exists())
        self.assertTrue((state / "burnbar-source" / "scan-cache.json").exists())

    def test_emit_leaves_out_points_older_than_the_window(self):
        self.write_claude("server", [claude_turn(self.now - 20 * 3600_000, "msg_old", 100),
                                     claude_turn(self.now - 60_000, "msg_new", 100)])
        ids = [pt[2] for _, pt in self.emit("server")["lanes"]["claude"]]
        self.assertEqual(ids, ["msg_new"])

    # ── merge ───────────────────────────────────────────────────────────────
    def test_a_source_adds_its_turns_and_sessions(self):
        self.write_claude("laptop", [claude_turn(self.now - 60_000, "msg_l", 100)])
        self.write_claude("server", [claude_turn(self.now - 50_000, "msg_s", 200)])
        self.write_codex("server", [codex_event(self.now - 40_000, 1000, 50)])
        d = self.collect("server")
        self.assertEqual(d["claude"]["total"], 110 + 210)
        self.assertEqual(d["claude"]["turns"], 2)
        self.assertEqual(d["claude"]["sessions"], 2)
        self.assertEqual(d["codex"]["total"], 1050)
        self.assertTrue(d["presence"]["codex"], "a lane the server uses shows on the laptop")
        self.assertEqual(d["sources"][0]["host"], "server")
        self.assertTrue(d["sources"][0]["ok"])

    def test_the_same_message_seen_from_two_machines_counts_once(self):
        """A synced or shared transcript dir: the message id is the API's."""
        self.write_claude("laptop", [claude_turn(self.now - 60_000, "msg_same", 100)])
        self.write_claude("server", [claude_turn(self.now - 60_000, "msg_same", 100)])
        d = self.collect("server")
        self.assertEqual(d["claude"]["total"], 110)
        self.assertEqual(d["claude"]["turns"], 1)

    def test_kimi_on_a_source_lands_in_kimi(self):
        self.write_claude("server", [claude_turn(self.now - 60_000, "msg_k", 700, model="kimi-k2")])
        d = self.collect("server")
        self.assertEqual(d["kimi"]["total"], 710)
        self.assertEqual(d["claude"]["total"], 0)

    def test_grok_agent_host_ledger_counts_here_and_on_a_source(self):
        self.write_grok_ledger("laptop", [self.grok_turn(60_000, "t1")])
        self.write_grok_ledger("server", [self.grok_turn(50_000, "t2"),
                                          self.grok_turn(20 * 3600_000, "old")])
        g = self.collect("server")["grok"]
        self.assertEqual((g["total"], g["turns"], g["sessions"]), (700, 2, 2))
        self.assertEqual(g["split"], {"input": 600, "cacheWrite": 0, "output": 100, "cacheRead": 1400})
        self.assertEqual(g["byModel"], {"grok-4.7": 700})

    def test_a_grok_session_with_both_records_counts_once(self):
        self.write_grok_ledger("laptop", [self.grok_turn(60_000, "t1")], session="both")
        d = self.home("laptop") / ".grok" / "sessions" / "proj" / "both"
        d.mkdir(parents=True)
        rows = [{"params": {"_meta": {"promptId": "p", "totalTokens": n,
                                      "turnStartMs": self.now - 60_000}}} for n in (100, 900)]
        (d / "updates.jsonl").write_text("\n".join(map(json.dumps, rows)) + "\n")
        g = self.collect()["grok"]
        self.assertEqual((g["total"], g["turns"]), (350, 1))

    def test_malformed_grok_ledger_rows_are_skipped(self):
        self.write_grok_ledger("laptop", [None, {}, self.grok_turn(60_000, "bad", inputTokens=-1),
                                          self.grok_turn(60_000, "bad2", endedAt="soon"),
                                          self.grok_turn(60_000, "good")])
        d = self.home("laptop") / ".grok" / "agent-host" / "sessions" / "broken"
        d.mkdir()
        (d / "usage.json").write_text("{half")
        self.assertEqual(self.collect()["grok"]["total"], 350)

    def test_a_down_source_is_reported_and_counts_nothing(self):
        self.write_claude("laptop", [claude_turn(self.now - 60_000, "msg_l", 100)])
        d = self.collect("down")
        self.assertEqual(d["claude"]["total"], 110)
        self.assertFalse(d["sources"][0]["ok"])
        self.assertIn("Connection refused", d["sources"][0]["error"])

    def test_a_source_is_asked_at_most_every_refresh_and_its_answer_reused(self):
        self.write_claude("server", [claude_turn(self.now - 60_000, "msg_s", 200)])
        first = self.collect("server")
        second = self.collect("server")
        self.assertEqual(self.log.read_text().split(), ["server"], "the second run must not ssh")
        self.assertEqual(second["claude"]["total"], first["claude"]["total"])
        self.assertTrue(second["sources"][0]["ok"])

    def test_a_held_answer_survives_a_failed_ask(self):
        self.write_claude("server", [claude_turn(self.now - 60_000, "msg_s", 200)])
        self.collect("server")
        state_file = self.home("laptop") / ".state" / "omarchy" / "burnbar" / "sources.json"
        held = json.loads(state_file.read_text())
        held["server"]["askedAt"] = 0              # due again
        state_file.write_text(json.dumps(held))
        (self.home("server") / ".claude").rename(self.home("server") / "gone")
        (self.bin / "ssh").write_text("#!/bin/sh\necho 'ssh: timeout' >&2\nexit 255\n")
        d = self.collect("server")
        self.assertEqual(d["claude"]["total"], 210, "points already fetched stay true")
        self.assertFalse(d["sources"][0]["ok"])

    def test_a_host_that_never_reads_stdin_times_out(self):
        """Connected but stalled: the script is bigger than a pipe buffer, so a
        bare write would hang until the widget's watchdog killed everything."""
        (self.bin / "ssh").write_text("#!/bin/sh\nexec sleep 60\n")
        self.write_claude("laptop", [claude_turn(self.now - 60_000, "msg_l", 100)])
        start = time.monotonic()
        d = self.collect("server")
        self.assertLess(time.monotonic() - start, 30)
        self.assertIn("timed out", d["sources"][0]["error"])
        self.assertEqual(d["claude"]["total"], 110)

    def test_a_malformed_answer_is_dropped_whole(self):
        (self.bin / "ssh").write_text("#!/bin/sh\necho '{\"v\":1,\"lanes\":{\"claude\":[[\"k\",[\"x\",5]]]}}'\n")
        d = self.collect("server")
        self.assertEqual(d["claude"]["total"], 0)

    def test_hostile_source_names_are_refused(self):
        d = self.collect("-oProxyCommand=touch pwned", "server")
        self.assertEqual([s["host"] for s in d["sources"]], ["server"])
        self.assertFalse((self.tmp / "pwned").exists())

    def test_this_machine_as_a_source_is_not_counted_twice(self):
        self.write_claude("laptop", [claude_turn(self.now - 60_000, "msg_l", 100)])
        d = self.collect("localhost")
        self.assertEqual(d["claude"]["total"], 110)
        self.assertEqual(self.log.read_text(), "", "never ssh to itself")

    def test_sources_from_the_environment(self):
        self.write_claude("server", [claude_turn(self.now - 60_000, "msg_s", 200)])
        d = self.collect(env_extra={"BURNBAR_SOURCES": "server, down"})
        self.assertEqual([s["host"] for s in d["sources"]], ["server", "down"])
        self.assertEqual(d["claude"]["total"], 210)


if __name__ == "__main__":
    unittest.main()

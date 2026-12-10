#!/usr/bin/env python3
"""End-to-end test suite for TaskBoard local Brain, Autopilot, detached Workers, Universal Connectors, and MCP."""

from __future__ import annotations

import json
import os
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
BRAIN_LIB = REPO_ROOT / "brain" / "lib"
sys.path.insert(0, str(BRAIN_LIB))

from taskboard_brain import autopilot, chief, cli, config, connectors, learning, mcp_server, paths, projects, reconcile, service, sessions, tasks_db, worker  # noqa: E402


MOCK_AGENT_SCRIPT = """#!/usr/bin/env python3
import json
import os
import pathlib
import sys

prompt = sys.stdin.read()
cwd = pathlib.Path.cwd()

# If running in a task session dir, also write a real HTML preview deliverable to verify auto-discovery!
if "sessions" in str(cwd) and "Create preview" in prompt:
    pdir = cwd / "preview"
    pdir.mkdir(parents=True, exist_ok=True)
    (pdir / "index.html").write_text("<html><body><h1>Preview Ready</h1></body></html>", encoding="utf-8")

if "proactively advancing project" in prompt.lower():
    out = {
        "skip": False,
        "title": "Prepare Q2 launch checklist for Main Product",
        "summary_points": ["Reviewed project goals", "Prepared launch readiness checklist"],
        "proposed_action": "1. Verify QA sign-off\\n2. Finalize release notes\\n3. Schedule rollout window",
        "checkin_summary": "Drafted Q2 launch readiness checklist for review.",
        "needs_user": "Confirm target launch date"
    }
else:
    is_revision = "Latest Feedback / Human Decision" in prompt
    out = {
        "summary_points": [
            "Processed revision feedback" if is_revision else "Completed autonomous research and draft",
            "Verified all facts cleanly (drafts-only)"
        ],
        "proposed_action": (
            "Channel type: Microsoft Teams\\nRecipient / Channel: Jordan Lee\\n\\n"
            + ("Updated per your note: " if is_revision else "")
            + "Hey Jordan, Thursday works for the Q2 launch deck. I will share the link by 2pm."
        ),
        "next_step": "Review the draft and send when ready.",
        "questions": [
            {
                "question": "Prefer Teams replies with bullets or a single short line?",
                "options": ["Single short line", "Short bullets"],
                "why_it_matters": "Matches your Teams tone automatically."
            }
        ] if not is_revision else []
    }

print(json.dumps(out))
"""

MOCK_TEAMS_CONNECTOR = """#!/usr/bin/env python3
import json
print(json.dumps([
    {
        "external_id": "teams-msg-42",
        "title": "Reply to Jordan in Microsoft Teams about Q2 launch deck",
        "channel": "Microsoft Teams",
        "person": "Jordan Lee",
        "body": "Jordan asked if the Q2 launch deck will be ready by Thursday.",
        "url": "https://teams.microsoft.com/l/message/42",
        "priority": "high",
        "kind": "follow_up"
    }
]))
"""


class TaskBoardEndToEndTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory(prefix="taskboard-e2e-")
        self.root = Path(self.tmp.name)
        self.brain_home = self.root / "brain"
        self.support_dir = self.root / "support"
        self.db_path = self.support_dir / "tasks.sqlite3"
        self.agents_ui_path = self.root / "config" / "agents.json"

        self._old_env = dict(os.environ)
        os.environ["TASKBOARD_HOME"] = str(self.brain_home)
        os.environ["TASKOS_STORE_PATH"] = str(self.db_path)
        os.environ["TASKOS_AGENTS_PATH"] = str(self.agents_ui_path)
        os.environ["TASKBOARD_NO_NOTIFY"] = "1"
        os.environ.pop("TASKBOARD_NO_SPAWN", None)

        # Install executable mock custom agent CLI
        self.mock_cli = self.root / "mock-agent-cli"
        self.mock_cli.write_text(MOCK_AGENT_SCRIPT, encoding="utf-8")
        self.mock_cli.chmod(self.mock_cli.stat().st_mode | stat.S_IXUSR)

        config.init_brain(user_name="Sam Taylor", email_signoff="Thanks,\nSam", force=True)
        cfg = config.load_config()
        cfg["default_provider"] = "custom"
        for k in list(cfg["providers"].keys()):
            cfg["providers"][k]["enabled"] = (k == "custom")
        cfg["providers"]["custom"] = {
            "command": str(self.mock_cli),
            "args": [],
            "prompt_via": "stdin",
            "enabled": True,
        }
        config.save_config(cfg)

    def tearDown(self) -> None:
        os.environ.clear()
        os.environ.update(self._old_env)
        self.tmp.cleanup()

    def _wait_for_status(self, task_id: str, expected_status: str, timeout: float = 15.0) -> dict:
        deadline = time.time() + timeout
        last = {}
        while time.time() < deadline:
            t = tasks_db.get_task(task_id)
            if t:
                last = t
                if t.get("status") == expected_status:
                    return t
            time.sleep(0.15)
        self.fail(f"Task {task_id} did not reach status '{expected_status}' within {timeout}s (last={last.get('status')})")

    def test_01_worker_end_to_end_deliverable_and_learning(self) -> None:
        task = tasks_db.create_task(
            "Create preview for Q2 launch deck",
            status="needs_me",
            notes="Build a quick HTML preview and reply draft for Jordan.",
        )
        res = worker.run_task_worker(task["id"], reason="test")
        self.assertTrue(res["ok"], res)
        self.assertGreaterEqual(res["deliverables_count"], 1)

        updated = tasks_db.get_task(task["id"])
        self.assertEqual(updated["status"], "agent_review")
        self.assertIn("Hey Jordan", updated["proposed_action"])

        snap = sessions.snapshot()
        self.assertEqual(len(snap["active"]), 0)
        self.assertTrue(any(r["page_id"] == task["page_id"] for r in snap["review_ready"]))
        self.assertIn(task["page_id"].lower(), snap["deliverables_by_page"])
        deliv = snap["deliverables_by_page"][task["page_id"].lower()][0]
        self.assertEqual(deliv["kind"], "html_preview")
        self.assertEqual(deliv["rel_path"], "preview/index.html")

        # Clarifying question should have been added to Learning
        learn_payload = learning.build_payload()
        self.assertTrue(any("Teams replies" in q["question"] for q in learn_payload["questions"]))

    def test_02_autopilot_picks_up_open_tasks_and_respects_l0_and_safety(self) -> None:
        # Create an L0 track-only project + task (must NOT be picked up)
        projects.create_project("Board Legal", summary="Legal review", autonomy_level="L0", keywords=["legal-l0"])
        l0_task = tasks_db.create_task("Review legal-l0 NDA draft", status="needs_me")
        # Unsafe task (must NOT be picked up)
        unsafe_task = tasks_db.create_task("Deploy production database migration now", status="needs_me")
        # Normal eligible task (MUST be picked up and completed asynchronously!)
        normal_task = tasks_db.create_task("Follow up with Jordan on Q2 deck", status="needs_me")

        tick_res = autopilot.tick(sync_connectors=False, dispatch=True)
        self.assertTrue(tick_res["ok"])
        launched_ids = [x.get("task_id") for x in tick_res["launched"]]
        self.assertIn(normal_task["id"], launched_ids)
        self.assertNotIn(l0_task["id"], launched_ids)
        self.assertNotIn(unsafe_task["id"], launched_ids)

        done_task = self._wait_for_status(normal_task["id"], "agent_review")
        self.assertIn("Hey Jordan", done_task["proposed_action"])
        self.assertEqual(tasks_db.get_task(l0_task["id"])["status"], "needs_me")
        self.assertEqual(tasks_db.get_task(unsafe_task["id"])["status"], "needs_me")

    def test_03_deliver_decision_spawns_real_revision_worker(self) -> None:
        task = tasks_db.create_task("Reply to Jordan on Teams", status="needs_me")
        res = sessions.deliver_decision({
            "dedupe_key": "dec-revise-1",
            "page_id": task["page_id"],
            "title": task["title"],
            "decision_cli": "revise",
            "agent": "Operations & Comms",
            "text": "Mention that we can send the deck at 2pm sharp.",
        })
        self.assertTrue(res["ok"])
        self.assertTrue(res["spawned"])

        revised = self._wait_for_status(task["id"], "agent_review")
        self.assertIn("Updated per your note:", revised["proposed_action"])

    def test_04_chief_delegates_and_spawns_worker(self) -> None:
        old_stdout = sys.stdout
        from io import StringIO
        buf = StringIO()
        sys.stdout = buf
        try:
            code = chief.main(["ask", "--text", "Draft a Microsoft Teams follow-up for Jordan about Q2 launch", "--json"])
        finally:
            sys.stdout = old_stdout
        self.assertEqual(code, 0)
        payload = json.loads(buf.getvalue())
        self.assertTrue(payload["ok"])
        self.assertTrue(payload["delegated"])
        self.assertIsNotNone(payload["page_id"])

        finished = self._wait_for_status(payload["page_id"], "agent_review")
        self.assertIn("Hey Jordan", finished["proposed_action"])

    def test_05_universal_connectors_teams_and_transcript_folder_and_mcp(self) -> None:
        # 1. Drop a Granola/Fathom-style Markdown transcript into inbox/transcripts/
        tdir = connectors.transcripts_inbox_dir()
        (tdir / "weekly-product-sync.md").write_text(
            "# Weekly Product Sync\n\n## Action Items\n- Send updated Q2 roadmap to Priya by Friday\n- Share staging link with design team\n",
            encoding="utf-8",
        )
        # 2. Register a custom Microsoft Teams connector script
        teams_script = self.root / "teams_sync.py"
        teams_script.write_text(MOCK_TEAMS_CONNECTOR, encoding="utf-8")
        teams_script.chmod(teams_script.stat().st_mode | stat.S_IXUSR)
        connectors.add_custom_connector(
            "ms-teams",
            "Microsoft Teams",
            [sys.executable, str(teams_script)],
            kind="messaging",
            auto_work=False,
        )

        # First sync creates 3 deduplicated cards (2 transcript + 1 Teams)
        sync1 = connectors.sync_all()
        self.assertTrue(sync1["ok"])
        self.assertEqual(sync1["created"], 3, sync1)
        # Second sync must create 0 duplicates
        sync2 = connectors.sync_all()
        self.assertEqual(sync2["created"], 0, sync2)

        # 3. Verify MCP server exposes all 23 tools and handles inbox_ingest + autopilot_status
        list_resp = mcp_server.handle_message({"jsonrpc": "2.0", "id": 1, "method": "tools/list", "params": {}})
        tool_names = [t["name"] for t in list_resp["result"]["tools"]]
        self.assertEqual(len(tool_names), 23)
        for req_tool in ("inbox_ingest", "autopilot_status", "autopilot_tick", "connectors_list", "connectors_add"):
            self.assertIn(req_tool, tool_names)

        ing_resp = mcp_server.handle_message({
            "jsonrpc": "2.0",
            "id": 2,
            "method": "tools/call",
            "params": {
                "name": "inbox_ingest",
                "arguments": {
                    "source": "fathom",
                    "channel": "call_transcript",
                    "external_id": "fathom-call-99",
                    "title": "Follow up with Maya after Fathom demo call",
                    "body": "Maya asked for enterprise seat pricing.",
                    "person": "Maya Lin",
                    "auto_work": False,
                },
            },
        })
        self.assertFalse(ing_resp["result"]["isError"])
        ing_data = json.loads(ing_resp["result"]["content"][0]["text"])
        self.assertTrue(ing_data["ok"])
        self.assertFalse(ing_data["duplicate"])

    def test_06_reconciler_matches_swift_gmail_snapshot_schema(self) -> None:
        task = tasks_db.create_task(
            "Reply to Maya about enterprise pricing",
            status="needs_me",
            source_url="https://mail.google.com/mail/u/#all/thread1234567890",
            proposed_action="To: maya@example.com\nSubject: Re: Enterprise pricing\n\nHi Maya...",
        )
        # Write snapshot with exact Swift GmailRecentMessage JSON keys (threadID, dateISO)
        sent_path = self.support_dir / "recent-gmail-sent.json"
        sent_path.parent.mkdir(parents=True, exist_ok=True)
        sent_path.write_text(
            json.dumps({
                "exportedAt": "2099-01-01T00:00:00Z",
                "account": "sam@example.com",
                "messages": [
                    {
                        "id": "msg-1",
                        "threadID": "thread1234567890",
                        "dateISO": "2099-01-01T00:00:00Z",
                        "timestamp": 4070908800,
                        "from": "sam@example.com",
                        "to": "maya@example.com",
                        "cc": "",
                        "subject": "Re: Enterprise pricing",
                        "snippet": "Sent the quote.",
                        "labelIds": ["SENT"],
                        "direction": "outbound",
                    }
                ],
            }),
            encoding="utf-8",
        )
        res = reconcile.reconcile()
        self.assertEqual(res["updated"], 1)
        self.assertEqual(tasks_db.get_task(task["id"])["status"], "waiting")

    def test_07_launchagent_plist_generation_and_proactive_sweep(self) -> None:
        plist = service.build_plist(interval_seconds=180)
        self.assertEqual(plist["Label"], "dev.taskboard.autopilot")
        self.assertEqual(plist["StartInterval"], 180)
        self.assertIn("autopilot", plist["ProgramArguments"])
        self.assertIn("tick", plist["ProgramArguments"])

        sweep = worker.run_proactive_project_sweep("main-product")
        self.assertTrue(sweep["ok"], sweep)
        self.assertEqual(tasks_db.get_task(sweep["task_id"])["status"], "agent_review")
        proj = projects.get_project("main-product")
        self.assertGreaterEqual(len(proj.get("checkins") or []), 1)


if __name__ == "__main__":
    unittest.main(verbosity=2)

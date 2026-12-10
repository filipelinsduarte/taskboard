# TaskBoard Architecture

TaskBoard is designed as four cleanly separated layers so the native macOS UI stays fast, offline-safe, proactive, and completely agnostic to whichever AI agents and external tools you use.

```
┌──────────────────────────────────────────────────────────────────────────┐
│  Layer 1: Native macOS SwiftUI App (Sources/TaskBoardV2 + Shared)        │
│  - 4 Workspaces: Projects, All tasks, All agents, Learning               │
│  - Off-main SQLite worker + memoized sorting/filtering                   │
│  - Direct send (Gmail API, Microsoft Graph Outlook, Slack Web API)       │
│  - Durable disk-backed decision outbox (taskboard-v2-outbox.json)        │
│  - Chief of Staff (Cmd+K) & per-card chat with inline draft cards        │
└───────────────────┬──────────────────────────────────┬───────────────────┘
                    │ SQLite WAL (tasks.sqlite3)       │ CLI / JSON stdio
                    ▼                                  ▼
┌────────────────────────────────────┐   ┌─────────────────────────────────┐
│  Layer 2: Local Task Store         │   │  Layer 3: Local Brain &         │
│  ~/Library/Application Support/    │   │           Autopilot Runtime     │
│    TaskOS/tasks.sqlite3            │◄──┤  ~/.taskboard/ (pure Python 3)  │
│  + Optional Notion 2-way sync      │   │  - autopilot.py (LaunchAgent)   │
│  + taskos CLI (Swift)              │   │  - worker.py (detached runners) │
│  + Gmail/Outlook reconciler        │   │  - chief.py (triage + delegate) │
└────────────────────────────────────┘   │  - connectors.py (universal bus)│
                                         │  - taskboard-mcp (23 MCP tools) │
                                         └────────┬───────────────┬────────┘
                                                  │               │
                 ┌────────────────────────────────┘               └────────────────┐
                 ▼                                                                 ▼
  Layer 4a: Any AI Agent / CLI                                      Layer 4b: Any Tool / Connector
  - Claude Code, Codex, Antigravity (agy),                          - Built-in: Gmail, Outlook, Slack,
    Gemini CLI, Cursor, Windsurf,                                     Fireflies, Notion, Transcript Folder
    OpenCode, Ollama, or Custom CLI                                 - Custom Connectors & inbox_ingest:
  - Inbound via MCP, outbound via CLI                                 Microsoft Teams, Granola, Fathom,
                                                                      Otter, Discord, Linear, Jira, etc.
```

## Key Design Decisions

1. **Proactive Local-First Autopilot (Zero Idle RAM):**
   `dev.taskboard.autopilot` (macOS LaunchAgent installed by `scripts/setup.sh`) invokes `taskboard-brain autopilot tick` every 3 minutes. The scheduler itself is deterministic stdlib Python with file locking, concurrency caps, WIP brakes, daily budgets, and cooldowns. Only when eligible work exists does it spawn detached background workers (`worker.py`), which stream live progress steps into `live-sessions.json`, auto-discover HTML/Markdown deliverables in `~/.taskboard/sessions/<sid>/`, move completed cards to **Agent review**, and post a macOS notification.

2. **Instant Human-in-the-Loop Execution:**
   Answering an agent question, requesting a revision, clicking Retry, or delegating from Chief of Staff (`Cmd+K`) immediately spawns a detached background worker instead of waiting for the next scheduled tick, with `decisions.jsonl` acting as a durable safety net.

3. **Tool-Agnostic Agents & Connectors:**
   - **Agents (Inbound & Outbound):** Any MCP-compatible agent connects to `taskboard-mcp` (23 tools). Outbound workers and chat auto-detect installed AI CLIs (`claude`, `codex`, `agy`, `gemini`, `opencode`, `cursor`, `ollama`, or `providers.custom`) with automatic model fallback. Workers also inherit any MCP servers configured in the user's AI CLI.
   - **External Tools:** Beyond built-in Gmail, Outlook, Slack, Notion, and Fireflies support, `connectors.py` provides a universal transcript drop-folder (`~/.taskboard/inbox/transcripts/`), pluggable command connectors (`~/.taskboard/config/connectors.json`), and the `inbox_ingest` MCP/CLI API so Microsoft Teams, Granola, Fathom, Otter, Discord, Linear, Jira, or webhooks work with zero Swift changes.

4. **Drafts-Only Safety Model:**
   Autonomous workers never send emails, Slack messages, Teams messages, or external mutations. They write ready-to-send drafts into `proposed_action` and respect per-project `L0`-`L3` autonomy tiers (`L0` blocks autonomous pickup completely).

5. **Stable Local Code-Signing for Keychain Reliability:**
   `scripts/setup.sh` creates a local self-signed `"TaskBoard Local Signing"` certificate so rebuilding TaskBoard never invalidates stored OAuth or API tokens.

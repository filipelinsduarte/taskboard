# TaskBoard

A native macOS command center for working alongside AI coding agents (Claude Code, OpenAI Codex, Cursor, Windsurf, Gemini CLI, Antigravity, OpenCode, Ollama, or any MCP-compatible agent).

TaskBoard brings all of your tasks, agent work-in-progress, reviewable drafts, HTML/localhost deliverables, projects, specialist agents, and preference learning into one fast SwiftUI app backed by a local SQLite store, a zero-dependency local Brain runtime, and a universal MCP server.

## One-Prompt Agent Setup (Recommended)

You do not have to wire everything up manually. Clone the repo and paste this prompt into **Claude Code, Codex, Cursor, Windsurf, Gemini CLI, OpenCode, or any coding agent**:

> Clone `https://github.com/filipelinsduarte/taskboard` (or open this repo) and follow `AGENT-SETUP.md` step by step to install TaskBoard on my Mac, connect all of my installed AI coding agents via MCP and hooks, and walk me through linking my email, Slack, Notion, or Fireflies accounts.

Your coding agent will handle building, code-signing, local Brain initialization, MCP wiring, and self-tests automatically.

## Manual Quick Start

Requirements: **macOS 15.0 (Sequoia) or newer**, Xcode Command Line Tools (`xcode-select --install`), Python 3.9+.

```bash
git clone https://github.com/filipelinsduarte/taskboard.git
cd taskboard
./scripts/setup.sh --user-name "Your Name"
```

Then open **Settings -> Connections (`Cmd+,`)** inside TaskBoard to connect Gmail, Outlook, Slack, Notion, or Fireflies (see [docs/CONNECTIONS.md](docs/CONNECTIONS.md)).

## What Is Included

### 1. Native macOS SwiftUI App (`~/Applications/TaskBoard.app`)
- **All tasks (Board & List):** Columns for **Needs me**, **Agents working**, **Agent review**, **Waiting**, and **Done / Archived**.
  - Parses structured action plans, fillable placeholders, editable Email drafts, and editable Slack drafts.
  - Sends directly via **Gmail**, **Outlook (Microsoft Graph)**, or **Slack** only after explicit confirmation (drafts only by default).
  - Opens agent deliverables (HTML previews, Markdown reports, PDFs, archives, and localhost dev servers) in one click.
  - Durable disk-backed outbox so answering an agent question or requesting a revision never drops if you close a window.
- **Projects:** Track projects, goals, progress, check-in cadences, and per-project autonomy tiers:
  - `L0` Track & Remind
  - `L1` Proactive Drafts (default)
  - `L2` Autonomous Build (branches/PRs, ask before external sends)
  - `L3` Scoped Autopilot
- **All agents:** View and manage your specialist agent roster, automatic keyword/domain routing, live session steps, and a conversational Create Agent modal.
- **Learning:**
  - **Play Quiz:** Quick card-deck answers to clarifying questions raised by your agents.
  - **Taste Lab:** A/B visual UI, website, motion, writing, email, and Slack tone picks compiled into `design-and-voice-dna.md`.
  - **Founder Lab:** Red-Flag Spotter, Priority Trade-Offs, Agent Decisions, and pinned Goals & Focus compiled into `founder-thinking-dna.md`.
- **Chief of Staff (`Cmd+K`) & Per-Card Chat:** Chat globally across your entire board or inside any task card, promote chat replies straight into sendable email/Slack drafts, and capture standing rules automatically.

### 2. Local-First Brain Runtime (`~/.taskboard`)
- Zero external Python dependencies (pure Python 3 standard library).
- Runs 100% locally on a single MacBook out of the box, with optional remote SSH host support (e.g., an always-on Mac mini or Linux server) via `~/.taskboard/config.json`.
- Auto-detects whichever AI CLIs you already have installed (`claude`, `codex`, `gemini`, `agy`, `opencode`, `ollama`, or a custom command).

### 3. Universal MCP Server & CLI (`taskboard-mcp`, `taskboard-tools`, `taskos`)
- Works with **any** MCP-compatible or CLI-capable AI coding agent.
- Exposes 18 MCP tools (`taskboard_context`, `tasks_list/get/create/update`, `sessions_start/step/finish/add_deliverable`, `projects_*`, `agents_*`, `learning_*`).
- Writes directly to TaskBoard's SQLite store (`~/Library/Application Support/TaskOS/tasks.sqlite3`) and bumps the change revision so the Mac app updates live.

## Keyboard Shortcuts
- `Cmd+K` : Open Chief of Staff chat
- `Cmd+,` : Open Settings
- `Cmd+Opt+K` : Open Connections
- `Ctrl+Cmd+S` : Toggle sidebar

## Documentation
- [AGENT-SETUP.md](AGENT-SETUP.md) : Full autonomous installation & connection guide for AI coding agents
- [docs/CONNECTIONS.md](docs/CONNECTIONS.md) : Step-by-step setup for Gmail, Outlook, Slack, Notion, Fireflies, and optional remote SSH Brain
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) : Technical architecture across the SwiftUI app, SQLite/Notion store, and Brain/MCP layer

## License
MIT License. See [LICENSE](LICENSE).

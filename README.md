# TaskBoard

A native macOS command center for working alongside autonomous AI agents (Claude Code, OpenAI Codex, Antigravity, Cursor, Windsurf, Gemini CLI, OpenCode, Ollama, or any MCP/CLI-compatible agent).

TaskBoard brings all of your tasks, proactive background agent workers, reviewable drafts, HTML/localhost deliverables, projects, specialist agents, and preference learning into one fast SwiftUI app backed by a local SQLite store, a zero-dependency local Brain + Autopilot runtime, a universal connector bus, and an MCP server.

## One-Prompt Agent Setup (Recommended)

You do not have to wire everything up manually. Paste this prompt into **Claude Code, Codex, Antigravity, Cursor, Windsurf, Gemini CLI, OpenCode, or any coding agent**:

> Clone `https://github.com/filipelinsduarte/taskboard` and follow `AGENT-SETUP.md` step by step to install TaskBoard and its local Autopilot service on my Mac, connect all of my installed AI agents via MCP, and wire up whichever tools I use (email, Slack, Microsoft Teams, Discord, Fireflies, Granola, Fathom, Otter, Notion, Linear, etc.).

Your agent will handle building, code-signing, local Brain + Autopilot LaunchAgent installation, MCP wiring, custom connectors, and end-to-end self-tests automatically.

## Manual Quick Start

Requirements: **macOS 15.0 (Sequoia) or newer**, Xcode Command Line Tools (`xcode-select --install`), Python 3.9+.

```bash
git clone https://github.com/filipelinsduarte/taskboard.git
cd taskboard
./scripts/setup.sh --user-name "Your Name"
```

Then open **Settings -> Connections (`Cmd+,`)** inside TaskBoard to link Gmail, Outlook, Slack, Notion, or Fireflies, or configure any other tool (Microsoft Teams, Granola, Fathom, Otter, Discord, Linear, Jira) via [docs/CONNECTIONS.md](docs/CONNECTIONS.md).

## What Is Included

### 1. Native macOS SwiftUI App (`~/Applications/TaskBoard.app`)
- **All tasks (Board & List):** Columns for **Needs me**, **Agents working**, **Agent review**, **Waiting**, and **Done / Archived**.
  - Parses structured action plans, fillable placeholders, editable Email drafts, Slack drafts, and universal channel drafts (Microsoft Teams, Discord, LinkedIn, etc.).
  - Direct sending via **Gmail**, **Outlook (Microsoft Graph)**, or **Slack** only after explicit confirmation (drafts only by default).
  - Opens agent deliverables (HTML previews, Markdown reports, PDFs, archives, and localhost dev servers) in one click.
  - Durable disk-backed outbox so answering an agent question or requesting a revision immediately dispatches a background worker and never drops if you close a window.
- **Projects:** Track projects, goals, progress, check-in cadences, and per-project autonomy tiers:
  - `L0` Track & Remind (no autonomous pickup)
  - `L1` Proactive Drafts (default)
  - `L2` Autonomous Build (branches/PRs, ask before external sends)
  - `L3` Scoped Autopilot
- **All agents:** Specialist agent roster with keyword/domain routing, live session steps, and a conversational Create Agent builder.
- **Learning:**
  - **Play Quiz:** Quick card-deck answers to clarifying questions raised by your agents.
  - **Taste Lab:** A/B visual UI, website, motion, writing, email, and Slack tone picks compiled into `design-and-voice-dna.md`.
  - **Founder Lab:** Red-Flag Spotter, Priority Trade-Offs, Agent Decisions, and pinned Goals & Focus compiled into `founder-thinking-dna.md`.
- **Chief of Staff (`Cmd+K`) & Per-Card Chat:** Ask questions across your entire board or delegate tasks ("Research X", "Draft a reply to Y") to create a card and immediately spawn a background specialist worker.

### 2. Proactive Local Brain & Autopilot Runtime (`~/.taskboard`)
- Zero external Python dependencies (pure Python 3 standard library).
- **Runs 100% locally on your MacBook** via a lightweight macOS LaunchAgent (`dev.taskboard.autopilot`, 0 MB idle RAM between sweeps every 3 minutes), with optional 24/7 remote SSH Brain host support in `~/.taskboard/config.json`.
- **Proactive autonomous execution (drafts-only):**
  - **Tier 0 (Instant):** Clicking Answer, Request Revision, Retry, or delegating in Chief of Staff immediately spawns a detached background worker.
  - **Tier 1 (Open Task Pickup):** Automatically picks up eligible `Needs me` cards (respecting L0-L3 autonomy, WIP brake, concurrency caps, cooldowns, and safety filters), runs the matched specialist agent, attaches any generated HTML previews or reports, updates the draft, moves the card to **Agent review**, and sends a macOS notification.
  - **Tier 2 (Proactive Project Sweeps):** Periodically advances active `L1`-`L3` project goals with concrete proposals and logs project check-ins.
- **Tool-agnostic AI engines:** Auto-detects whichever AI CLIs you already have (`claude`, `codex`, `agy` / Antigravity, `gemini`, `opencode`, `cursor` / `agent`, `ollama`, or any `providers.custom` command). Because workers invoke your installed CLI, they also inherit any MCP servers you already connected (Teams, Slack, Granola, Linear, GitHub, etc.).

### 3. Universal Connector Bus & MCP Server (`taskboard-mcp`, `taskboard-tools`, `taskos`)
- **23 MCP tools** (`taskboard_context`, `tasks_*`, `sessions_*`, `projects_*`, `agents_*`, `learning_*`, `inbox_ingest`, `autopilot_status`, `autopilot_tick`, `connectors_list`, `connectors_add`).
- **Connect any communication or call transcript tool:**
  - Built-in direct support for **Gmail**, **Outlook**, **Slack**, **Notion**, and **Fireflies.ai**.
  - Zero-config **Transcript Drop-Folder** (`~/.taskboard/inbox/transcripts/`) for **Granola, Fathom, Otter.ai, Zoom, Microsoft Teams transcripts, MacWhisper, or Krisp**.
  - **Pluggable Custom Connectors** (`~/.taskboard/config/connectors.json`) + universal `inbox_ingest` API for **Microsoft Teams, Discord, Linear, Jira, GitHub, HubSpot, Zapier/Make/n8n**, or any internal script.

## Useful Commands
```bash
taskboard-brain doctor              # Inspect Brain, installed AI CLIs, Autopilot, and service status
taskboard-brain service status      # Check background LaunchAgent (install | uninstall | status)
taskboard-brain autopilot tick      # Run one connector sync + autonomous dispatch sweep now
taskboard-brain autopilot pause     # Pause background pickup (resume with: autopilot resume)
taskboard-brain connectors list     # View built-in and custom tool connectors
```

## Keyboard Shortcuts
- `Cmd+K` : Open Chief of Staff chat / delegation
- `Cmd+,` : Open Settings
- `Cmd+Opt+K` : Open Connections
- `Ctrl+Cmd+S` : Toggle sidebar

## Documentation
- [AGENT-SETUP.md](AGENT-SETUP.md) : Full autonomous installation, Autopilot, and tool-wiring playbook for AI coding agents
- [docs/CONNECTIONS.md](docs/CONNECTIONS.md) : Step-by-step setup for Gmail, Outlook, Slack, Microsoft Teams, Fireflies, Granola/Fathom/Otter, Notion, custom connectors, and optional remote SSH Brain
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) : Technical architecture across the SwiftUI app, SQLite store, Autopilot/Worker engine, and universal connector/MCP layer

## License
MIT License. See [LICENSE](LICENSE).

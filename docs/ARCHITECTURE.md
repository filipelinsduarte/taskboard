# TaskBoard Architecture

TaskBoard is designed as three cleanly separated layers so the native macOS UI stays fast, offline-safe, and completely decoupled from whichever AI coding agent(s) you use.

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
│  Layer 2: Local Task Store         │   │  Layer 3: Brain Runtime & MCP   │
│  ~/Library/Application Support/    │   │  ~/.taskboard/ (local-first)    │
│    TaskOS/tasks.sqlite3            │◄──┤  - taskboard-brain CLI          │
│  + Optional Notion 2-way sync      │   │  - taskboard-tools CLI          │
│  + taskos CLI (Swift)              │   │  - taskboard-chief & chat-stdin │
│  + Gmail activity reconciler       │   │  - taskboard-mcp (JSON-RPC 2.0) │
└────────────────────────────────────┘   └────────────────┬────────────────┘
                                                          │ stdio MCP / hooks
                         ┌────────────────────────────────┼────────────────┐
                         ▼                                ▼                ▼
                   Claude Code                          Codex         Cursor / Windsurf
                                                                      Gemini / OpenCode
```

## Key Design Decisions

1. **Local-First by Default, Optional Remote SSH:**
   `BrainTransport` ([Sources/Shared/BrainTransport.swift](../Sources/Shared/BrainTransport.swift)) reads `~/.taskboard/config.json`. When `remote.enabled` is `false` (default), every Brain command executes locally in milliseconds. When `remote.enabled` is `true`, commands route over hardened SSH with automatic stale-socket cleanup and Tailscale failover.

2. **Agent-Agnostic Integration (Inbound & Outbound):**
   - **Inbound (Agents -> TaskBoard):** Any MCP client connects to `taskboard-mcp` (pure Python 3 stdio JSON-RPC 2.0) to read Brain context, create/update SQLite tasks, stream live session steps, attach HTML/localhost deliverables, and record learned rules.
   - **Outbound (TaskBoard -> Agents):** `taskboard-chat-stdin` auto-detects installed AI CLIs (`claude`, `codex`, `gemini`, `agy`, `opencode`, `ollama`, or a custom command) so Chief of Staff, per-card chat, Taste Lab generation, and Founder Lab generation work regardless of which AI tool you subscribe to.

3. **Drafts-Only Safety Model:**
   Agents never send emails or Slack messages directly. They write the final ready-to-send draft into the task card's `proposed_action`, and only the human clicking Send + confirming in TaskBoard triggers Gmail, Outlook, or Slack delivery.

4. **Stable Local Code-Signing for Keychain Reliability:**
   macOS ties Keychain ACLs to an app's code signature. `scripts/setup.sh` creates a local self-signed `"TaskBoard Local Signing"` certificate so rebuilding TaskBoard never invalidates stored OAuth or API tokens.

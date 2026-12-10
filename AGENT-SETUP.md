# TaskBoard Agent Setup Playbook

> **For AI coding agents (Claude Code, Codex, Antigravity, Cursor, Windsurf, Gemini CLI, OpenCode, Cline, Aider, or any terminal agent):**
> Follow these steps in order to install TaskBoard and its proactive local Autopilot service on the user's Mac, connect all of their installed AI agents, initialize their local Brain, and wire up whichever communication, call transcript, and task tools they actually use.
>
> **Safety rules during setup:**
> - Never print or commit API keys, OAuth tokens, or client secrets.
> - Always create backups before editing existing agent config files (`scripts/connect-agents.py` does this automatically).
> - Never send real emails, Slack messages, Teams messages, or external actions during testing.

---

## Step 1: Ask the user 3 quick questions up front

Before running the installer, ask the user:
1. **Your display name and default email sign-off** (for example: `Sam Taylor` and `Thanks,\nSam`).
2. **Which AI agent(s) should run background work** (auto-detected: Claude Code, Codex, Antigravity `agy`, Gemini CLI, OpenCode, Cursor CLI, Ollama, or any custom CLI command).
3. **Which external tools you want connected today (pick any):**
   - Email: Gmail, Outlook / Microsoft 365, or both
   - Messaging: Slack, Microsoft Teams, Discord, or another chat tool
   - Call transcripts: Fireflies.ai, Granola, Fathom, Otter.ai, Zoom, Microsoft Teams transcripts, MacWhisper, or another tool
   - Task / issue sync: Local SQLite only (default), Notion 2-way sync, Linear, Jira, or GitHub
   - Optional 24/7 remote Brain host over SSH (skip if running everything on one MacBook)

---

## Step 2: Verify macOS prerequisites

Run:
```bash
sw_vers
swift --version
python3 --version
```

Requirements:
- macOS 15.0 (Sequoia) or newer
- Swift 6 / Xcode Command Line Tools (`xcode-select --install` if missing)
- Python 3.9+

---

## Step 3: Run the automated installer

From the repository root, run:
```bash
chmod +x scripts/setup.sh scripts/build.sh scripts/connect-agents.py
./scripts/setup.sh --user-name "<USER_NAME>"
```
(Pass `--no-autopilot` only if the user explicitly wants manual-only mode with no background task pickup.)

What `scripts/setup.sh` does automatically:
1. Creates a stable local code-signing identity (`TaskBoard Local Signing`) in the login Keychain so macOS Keychain tokens stay trusted across future rebuilds.
2. Builds release binaries for `TaskBoard` and `taskos` via SwiftPM, signs `TaskBoard.app`, and installs it to `~/Applications/TaskBoard.app`.
3. Installs `taskos`, `taskboard-brain`, `taskboard-tools`, `taskboard-chief`, `taskboard-chat-stdin`, and `taskboard-mcp` into `~/.local/bin` and `~/.taskboard/bin`, plus the reconciler and auto-dispatch shims in `~/Library/Application Support/TaskOS/`.
4. Initializes `~/.taskboard/` (`config.json`, `config/agents.json`, `config/projects.json`, `config/connectors.json`, `inbox/transcripts/`, `memory/hard-rules.md`, `memory/profile.md`, `memory/LEARNED-PREFERENCES.md`, starter Learning questions, and the SQLite schema).
5. Runs `scripts/connect-agents.py` to auto-detect installed AI coding agents and wire the `taskboard` MCP server (and session hooks where supported).
6. Installs and loads the lightweight macOS LaunchAgent `~/Library/LaunchAgents/dev.taskboard.autopilot.plist` so background specialist agents automatically pick up eligible tasks, process user decisions, sync enabled connectors, and run proactive L1-L3 project sweeps every 3 minutes (0 MB idle RAM between sweeps).
7. Runs TaskBoard's built-in `--selftest-draft-meta` suite and launches `~/Applications/TaskBoard.app`.

If the user provided a custom email sign-off or preferred default AI provider, update `email_signoff` and `default_provider` in `~/.taskboard/config.json` and `~/.taskboard/memory/profile.md`.

---

## Step 4: Ensure `~/.local/bin` is on PATH and verify everything

Check that `~/.local/bin` is in `~/.zshrc` or `~/.bashrc`. If missing, offer to add:
```bash
export PATH="$HOME/.local/bin:$PATH"
```

Run the doctor, service, and MCP handshake checks:
```bash
~/.local/bin/taskboard-brain doctor
~/.local/bin/taskboard-brain service status
printf '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}\n{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}\n' | ~/.local/bin/taskboard-mcp
```

Confirm:
- `"ok": true` from `taskboard-brain doctor`
- At least one AI CLI shows `"installed": true` (or configure `providers.custom` in `~/.taskboard/config.json`)
- `"loaded": true` from `taskboard-brain service status` (if Autopilot is enabled)
- `taskboard-mcp` returns the 23 tools cleanly

---

## Step 5: Connect any AI coding agent (inbound MCP + outbound worker)

`scripts/connect-agents.py` automatically wires:
- **Claude Code** (`~/.claude.json` + `~/.claude/settings.json` hooks)
- **OpenAI Codex** (`~/.codex/config.toml`)
- **Antigravity (`agy`)** (`~/.gemini/config/mcp_config.json`)
- **Gemini CLI** (`~/.gemini/settings.json`)
- **Cursor** (`~/.cursor/mcp.json`)
- **Windsurf** (`~/.codeium/windsurf/mcp_config.json`)
- **OpenCode** (`~/.config/opencode/opencode.json`)

For **any other MCP-compatible agent** (Cline, Roo Code, Continue, Zed, custom runner), register a stdio MCP server:
- **Command:** `~/.local/bin/taskboard-mcp`
- **Args:** `[]`

For **any custom CLI agent** to run TaskBoard's outbound chat and background Autopilot workers, configure `providers.custom` in `~/.taskboard/config.json`:
```json
"default_provider": "custom",
"providers": {
  "custom": {
    "command": "/path/to/your-agent-cli",
    "args": ["--non-interactive"],
    "prompt_via": "stdin",
    "enabled": true
  }
}
```
(Use `"{prompt}"` inside `args` or `"prompt_via": "arg"` if the CLI takes the prompt as a command-line argument instead of stdin.)

### Optional: Add shared global instructions for your coding agents

Offer to add this short rule block to the user's agent instruction files (`~/.claude/CLAUDE.md`, `~/.codex/AGENTS.md`, `~/.gemini/GEMINI.md`, Cursor rules, etc.):

```markdown
## TaskBoard Integration
- At the start of a session, call the `taskboard_context` MCP tool (or run `~/.local/bin/taskboard-brain context`) to load hard rules, learned preferences, active projects, and L0-L3 autonomy levels.
- Drafts only: never send emails, Slack/Teams messages, commits, pushes, PRs, or irreversible external actions without explicit approval.
- When working on a task, call `sessions_start` -> `sessions_step` -> `sessions_add_deliverable` (for HTML previews, reports, or localhost URLs) -> `sessions_finish` so progress appears live in TaskBoard's Agents working and Agent review columns.
- When drafting an outbound message, write the real ready-to-send message in the user's voice (never instructions) into `proposed_action` via `tasks_create` or `tasks_update`.
```

---

## Step 6: Wire whichever external tools the user wants (completely tool-agnostic)

Use exact instructions from [docs/CONNECTIONS.md](docs/CONNECTIONS.md) to connect ONLY the tools the user chose in Step 1:

- **Gmail:** Download a Google Cloud Desktop OAuth JSON, open **TaskBoard -> Settings -> Connections -> Gmail -> Import JSON -> Connect Gmail**, and verify with `~/Applications/TaskBoard.app/Contents/MacOS/TaskBoard --selftest-gmail-ready`. Works with any Gmail or Google Workspace account.
- **Outlook / Microsoft 365:** Connect Entra app credentials in **Settings -> Connections -> Outlook** and verify with `--selftest-outlook-ready`.
- **Slack:** Paste a personal `xoxp-...` User OAuth Token in **Settings -> Connections -> Slack**.
- **Microsoft Teams, Discord, Linear, Jira, GitHub, or any other tool:**
  - Option A (pull on every Autopilot sweep): Write a small script that fetches unread/assigned items and prints a JSON array to stdout, then register it with:
    ```bash
    ~/.local/bin/taskboard-brain connectors add \
      --id ms-teams --name "Microsoft Teams" --kind messaging \
      --command python3 ~/.taskboard/connectors/teams_sync.py
    ```
  - Option B (push / webhook / agent MCP): Push incoming events directly into TaskBoard via MCP tool `inbox_ingest` or CLI `~/.local/bin/taskboard-tools inbox ingest --title "..." --source teams --channel "Microsoft Teams" --body "..." --auto-work`.
  - Option C (agent-native MCP inheritance): Connect a Teams/Slack/Granola/Linear MCP server directly to the user's AI CLI (Claude Code, Codex, Antigravity, etc.); TaskBoard's background workers automatically inherit it during execution.
- **Call transcripts (Fireflies, Granola, Fathom, Otter, Zoom, Teams transcripts, MacWhisper, Krisp):**
  - **Fireflies.ai:** Paste the Fireflies API key in **Settings -> Connections -> Fireflies**.
  - **Any other transcript tool:** Point exports or a sync script at `~/.taskboard/inbox/transcripts/` (`.md`, `.txt`, `.vtt`, `.json`), or register a custom connector / push via `inbox_ingest`. Autopilot extracts action items and creates deduplicated cards automatically.
- **Notion (optional):** Paste integration token + database ID in **Settings -> Connections -> Notion**.

---

## Step 7: End-to-end live verification (including proactive Autopilot!)

Verify BOTH manual card creation AND proactive autonomous execution:

1. Create a harmless sample task in `needs_me`:
```bash
~/.local/bin/taskboard-tools taskboard create \
  --title "Summarize my TaskBoard setup and suggest 3 first workflows" \
  --status needs_me \
  --notes "Verify that autonomous worker execution, live progress streaming, and Agent review work end to end."
```
2. Trigger one Autopilot tick (or watch it auto-pick up within 3 minutes):
```bash
~/.local/bin/taskboard-brain autopilot tick
```
3. Confirm the card appears in **Agents working**, completes cleanly into **Agent review** with a concrete summary/draft, and ask the user before archiving the test card.
4. Remind the user to restart any already-open AI coding agents so they pick up the newly registered `taskboard` MCP server.

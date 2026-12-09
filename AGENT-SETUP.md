# TaskBoard Agent Setup Playbook

> **For AI coding agents (Claude Code, Codex, Cursor, Windsurf, Gemini CLI, Antigravity, OpenCode, Cline, Aider, or any terminal agent):**
> Follow these steps in order to install TaskBoard on the user's Mac, connect all of their installed AI coding agents, initialize their local Brain, and help them hook up their email, Slack, Notion, and Fireflies accounts.
>
> **Safety rules during setup:**
> - Never print or commit API keys, OAuth tokens, or client secrets.
> - Always create backups before editing existing agent config files (`scripts/connect-agents.py` does this automatically).
> - Never send real emails or Slack messages during testing.

---

## Step 1: Ask the user 2 quick questions up front

Before running the installer, ask the user:
1. **Your display name and default email sign-off** (for example: `Alex Rivera` and `Thanks,\nAlex`).
2. **Which tools you want to connect today:**
   - AI coding agents (auto-detected: Claude Code, Codex, Cursor, Windsurf, Gemini CLI / Antigravity, OpenCode, Ollama)
   - Email: Gmail, Outlook / Microsoft 365, or both
   - Messaging: Slack workspaces
   - Task sync: Notion database (optional; TaskBoard works 100% locally with SQLite even without Notion)
   - Meeting transcripts: Fireflies API (optional)
   - Optional 24/7 remote Brain host over SSH (e.g., a second Mac mini; skip if running everything on one MacBook)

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

What `scripts/setup.sh` does automatically:
1. Creates a stable local code-signing identity (`TaskBoard Local Signing`) in the login Keychain so macOS Keychain tokens (Notion, Gmail, Outlook, Slack, Fireflies) stay trusted across future rebuilds.
2. Builds release binaries for `TaskBoard` and `taskos` via SwiftPM, signs `TaskBoard.app`, and installs it to `~/Applications/TaskBoard.app`.
3. Installs `taskos`, `taskboard-brain`, `taskboard-tools`, `taskboard-chief`, `taskboard-chat-stdin`, and `taskboard-mcp` into `~/.local/bin` and `~/.taskboard/bin`.
4. Initializes `~/.taskboard/` (`config.json`, `memory/hard-rules.md`, `memory/profile.md`, `memory/LEARNED-PREFERENCES.md`, starter `config/agents.json`, starter `config/projects.json`, starter Learning questions, and the SQLite schema).
5. Runs `scripts/connect-agents.py` to auto-detect every installed AI coding agent on the machine and wire the `taskboard` MCP server (and session hooks where supported).
6. Runs TaskBoard's built-in `--selftest-draft-meta` verification suite.
7. Launches `~/Applications/TaskBoard.app`.

If the user provided a custom email sign-off, update `email_signoff` in `~/.taskboard/config.json` and `~/.taskboard/memory/profile.md`.

---

## Step 4: Ensure `~/.local/bin` is on PATH and verify everything

Check that `~/.local/bin` is in the user's shell profile (`~/.zshrc` or `~/.bashrc`). If missing, offer to add:
```bash
export PATH="$HOME/.local/bin:$PATH"
```

Then run the doctor and MCP handshake checks:
```bash
~/.local/bin/taskboard-brain doctor
printf '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}\n{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}\n' | ~/.local/bin/taskboard-mcp
```

Confirm:
- `"ok": true` from `taskboard-brain doctor`
- At least one AI CLI shows `"installed": true`
- `taskboard-mcp` returns the tool list cleanly

---

## Step 5: Connect any custom or additional AI coding agent

`scripts/connect-agents.py` automatically wires:
- **Claude Code** (`~/.claude.json` + `~/.claude/settings.json` hooks)
- **OpenAI Codex** (`~/.codex/config.toml`)
- **Cursor** (`~/.cursor/mcp.json`)
- **Windsurf** (`~/.codeium/windsurf/mcp_config.json`)
- **Gemini CLI / Antigravity** (`~/.gemini/settings.json`)
- **OpenCode** (`~/.config/opencode/opencode.json`)

For **any other MCP-compatible agent** (Cline, Roo Code, Continue, Zed, custom runner), add a stdio MCP server pointing to:
- **Command:** `~/.local/bin/taskboard-mcp`
- **Args:** `[]`

For **CLI-only agents** without MCP support, tell the agent to use:
- `~/.local/bin/taskboard-brain context` (load rules, preferences, projects, and open tasks)
- `~/.local/bin/taskboard-tools taskboard list|get|create|update`
- `~/.local/bin/taskboard-brain sessions start|step|finish`
- `~/.local/bin/taskos add|list|update|done`

### Optional: Add shared global instructions for your coding agents

Ask the user if they want to add this short rule block to their agent instruction file(s) (`~/.claude/CLAUDE.md`, `~/.codex/AGENTS.md`, Cursor rules, etc.) so every future session integrates seamlessly with TaskBoard:

```markdown
## TaskBoard Integration
- At the start of a session, call the `taskboard_context` MCP tool (or run `~/.local/bin/taskboard-brain context`) to load hard rules, learned preferences, active projects, and L0-L3 autonomy levels.
- Drafts only: never send emails, Slack messages, commits, pushes, PRs, or irreversible external actions without explicit approval.
- When working on a task, call `sessions_start` -> `sessions_step` -> `sessions_add_deliverable` (for HTML previews, reports, or localhost URLs) -> `sessions_finish` so progress appears live in TaskBoard's Agents working and Agent review columns.
- When drafting an email or Slack reply, write the real ready-to-send message in the user's voice (never instructions) into `proposed_action` via `tasks_create` or `tasks_update`.
```

---

## Step 6: Walk the user through external connections

Guide the user through connecting only the services they picked in Step 1 inside **TaskBoard -> Settings -> Connections (`Cmd+,`)**, using exact instructions from [docs/CONNECTIONS.md](docs/CONNECTIONS.md):
- **Gmail:** Connect OAuth credentials and verify with `~/Applications/TaskBoard.app/Contents/MacOS/TaskBoard --selftest-gmail-ready`.
- **Outlook / Microsoft 365:** Connect Entra app credentials and verify with `~/Applications/TaskBoard.app/Contents/MacOS/TaskBoard --selftest-outlook-ready`.
- **Slack:** Create a personal Slack app with `chat:write`, `channels:read`, `groups:read`, `im:read`, `im:write`, `mpim:read`, `users:read`, paste the `xoxp-...` User OAuth Token in Connections, and verify auth.test.
- **Notion (optional):** Create an internal Notion integration, share your tasks database with it, and paste the token + database ID in Connections.
- **Fireflies (optional):** Paste your Fireflies API key in Connections.
- **Remote 24/7 Brain host (optional):** Configure `remote.enabled: true` and SSH host details in `~/.taskboard/config.json` (see [docs/CONNECTIONS.md](docs/CONNECTIONS.md)).

---

## Step 7: End-to-end live verification

Create a quick sample card through `taskboard-tools`, verify it appears live in the TaskBoard window, and ask the user to confirm before archiving it:

```bash
~/.local/bin/taskboard-tools taskboard create \
  --title "Welcome to TaskBoard (setup test)" \
  --status agent_review \
  --agent "Chief of Staff" \
  --notes "Your local Brain, SQLite store, and MCP server are connected."
```

Remind the user to restart any already-open AI coding agents (Claude Code, Codex, Cursor, etc.) so they pick up the newly registered `taskboard` MCP server.

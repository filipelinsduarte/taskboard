# Connecting External Tools to TaskBoard

TaskBoard works 100% locally out of the box with SQLite, your installed AI agents, and its local Autopilot background worker. Every external integration below is optional and tool-agnostic.

Open **Settings -> Connections (`Cmd+,`)** inside TaskBoard for built-in integrations, or use the Universal Connector Bus (`~/.taskboard/config/connectors.json`, `~/.taskboard/inbox/transcripts/`, and `inbox_ingest`) to connect any other communication, transcript, or project tool.

---

## 1. Gmail (Any Google or Google Workspace Account)

1. Open [Google Cloud Console](https://console.cloud.google.com/) and create or pick a project.
2. Enable the **Gmail API** (and optionally **Google People API** for contact autocomplete).
3. Configure the OAuth Consent Screen (External -> Testing -> add your email address as a Test User).
4. Create an **OAuth Client ID** of type **Desktop app** and download the JSON file.
5. In TaskBoard -> **Settings -> Connections -> Gmail**, click **Import JSON...**, select the downloaded JSON file, and click **Connect Gmail** to complete browser sign-in.
6. Verify from Terminal:
   ```bash
   ~/Applications/TaskBoard.app/Contents/MacOS/TaskBoard --selftest-gmail-ready
   ```

TaskBoard automatically polls recent sent/inbound metadata every 5 minutes (read-only) so threads you reply to directly in Gmail automatically move to *Waiting*. To also auto-create cards from unanswered inbox emails, run:
```bash
taskboard-brain connectors enable email_inbox
```

---

## 2. Outlook / Microsoft 365 (Microsoft Graph)

1. Open [Microsoft Entra / Azure Portal](https://portal.azure.com/) -> **App registrations** -> **New registration**.
2. Set a redirect URI of type **Mobile and desktop applications** or **Web** matching `http://127.0.0.1` (loopback).
3. Under **API permissions**, add Microsoft Graph delegated permissions: `Mail.Read`, `Mail.Send`, `User.Read`, `offline_access`.
4. Copy the **Application (client) ID** and **Tenant ID** (and optional Client Secret if using Confidential mode).
5. Enter them in TaskBoard -> **Settings -> Connections -> Outlook** and sign in.
6. Verify:
   ```bash
   ~/Applications/TaskBoard.app/Contents/MacOS/TaskBoard --selftest-outlook-ready
   ```

---

## 3. Slack (Multi-Workspace Direct Send & Deep Links)

TaskBoard reads non-secret workspace metadata from Slack Desktop (if installed) for accurate `slack://` deep links. To send approved Slack drafts directly from TaskBoard:

1. Go to [api.slack.com/apps](https://api.slack.com/apps) -> **Create New App** -> **From scratch**.
2. Pick the Slack workspace you want to connect.
3. Under **OAuth & Permissions -> User Token Scopes**, add:
   - `chat:write`, `channels:read`, `groups:read`, `im:read`, `im:write`, `mpim:read`, `users:read`
4. Click **Install to Workspace** and copy the **User OAuth Token** (`xoxp-...`).
5. In TaskBoard -> **Settings -> Connections -> Slack**, click **Connect workspace** and paste the token.

---

## 4. Microsoft Teams, Discord, WhatsApp, or Any Other Communication Tool

TaskBoard is designed so you (or your AI agent) can connect **any** messaging tool in minutes via three mechanisms:

### Option A: Pluggable Custom Connector (Polled Automatically by Autopilot)
Write any small script (Python, Node, Bash, Go) that fetches unread mentions/DMs (for example, via Microsoft Graph `/me/chats` for **Microsoft Teams**, Discord API, or Slack `conversations.history`) and prints a JSON array to stdout:

```json
[
  {
    "external_id": "teams-msg-98123",
    "title": "Reply to Jordan in Microsoft Teams: Q2 launch timeline",
    "channel": "Microsoft Teams",
    "person": "Jordan Lee",
    "body": "Jordan asked whether the Q2 launch deck will be ready by Thursday.",
    "url": "https://teams.microsoft.com/l/message/...",
    "priority": "high",
    "kind": "follow_up",
    "auto_work": true
  }
]
```

Register it once so Autopilot runs it automatically every 3 minutes:
```bash
taskboard-brain connectors add \
  --id ms-teams \
  --name "Microsoft Teams" \
  --kind messaging \
  --agent "Operations & Comms" \
  --command python3 ~/.taskboard/connectors/teams_sync.py
```

Autopilot deduplicates by `external_id`, creates the card, runs your specialist agent to prepare a ready-to-send reply draft, and lands it in **Agent review** (always drafts-only!).

### Option B: Push Events via CLI or MCP (`inbox_ingest`)
Any webhook, Power Automate flow, Zapier/Make/n8n job, or AI agent can push messages straight into TaskBoard:
```bash
taskboard-tools inbox ingest \
  --source teams \
  --channel "Microsoft Teams" \
  --external-id "teams-msg-98123" \
  --title "Reply to Jordan on Teams about Q2 launch" \
  --person "Jordan Lee" \
  --body "Can we lock the Q2 dates before Thursday?" \
  --auto-work
```
Or call the `inbox_ingest` MCP tool from any MCP-connected agent.

### Option C: Agent-Native MCP Tool Inheritance
If you connect a Microsoft Teams MCP server, Slack MCP server, Linear MCP server, or GitHub MCP server to your AI coding CLI (Claude Code, Codex, Antigravity, Cursor, etc.), TaskBoard's background Autopilot workers inherit those configured MCP tools automatically when researching and drafting replies.

---

## 5. Call Transcript Tools (Fireflies, Granola, Fathom, Otter, Zoom, Teams, MacWhisper, Krisp)

### Fireflies.ai (Built-In Direct API)
1. Copy your API key from [app.fireflies.ai/integrations/custom/fireflies](https://app.fireflies.ai/integrations/custom/fireflies).
2. Open **TaskBoard -> Settings -> Connections -> Fireflies** and paste your API key.
3. Autopilot automatically pulls recent calls, extracts your action items, deduplicates them, creates cards, and dispatches specialist workers to prep follow-ups!

### Any Other Call Transcript Tool (Built-In Universal Transcript Folder)
TaskBoard's `transcript_folder` connector is **enabled by default** and watches:
```
~/.taskboard/inbox/transcripts/
```
Drop `.md`, `.txt`, `.vtt`, or `.json` files exported from **Granola, Fathom, Otter.ai, Zoom, Microsoft Teams transcripts, MacWhisper, Krisp, or Loom** (manually, via Shortcuts/Hazel/Zapier/n8n, or via an agent script).

Supported JSON format (optional; plain Markdown/text with `## Action Items` or speaker headers works out of the box too):
```json
{
  "title": "Weekly Product Sync",
  "url": "https://app.fathom.video/calls/12345",
  "action_items": [
    "Send updated pricing sheet to Priya by Friday",
    "Share staging preview link with design team"
  ],
  "summary": "Agreed on May launch scope..."
}
```
On the next Autopilot tick (or immediately via `taskboard-brain autopilot tick`), TaskBoard extracts the action items, creates deduplicated cards, and dispatches background agents to draft the follow-ups.

---

## 6. Notion & Other Task Trackers (Optional)

TaskBoard runs natively on local SQLite (`~/Library/Application Support/TaskOS/tasks.sqlite3`) without Notion.

- **Notion 2-way sync:** Create an internal integration at [notion.so/profile/integrations](https://www.notion.so/profile/integrations), share your tasks database with it, and paste the token + database ID in **Settings -> Connections -> Notion**.
- **Linear, Jira, GitHub Issues, Asana, ClickUp:** Register a custom connector via `taskboard-brain connectors add` (same JSON schema as Section 4) or push assigned issues with `inbox_ingest`.

---

## 7. Any AI Coding Agent (Inbound & Outbound)

TaskBoard auto-detects and supports:
- **Claude Code** (`claude`)
- **OpenAI Codex** (`codex`)
- **Antigravity** (`agy`)
- **Gemini CLI** (`gemini`)
- **OpenCode** (`opencode`)
- **Cursor CLI** (`agent` / `cursor-agent`)
- **Ollama** (`ollama`, local open-weight models)
- **Custom CLI** (`providers.custom` in `~/.taskboard/config.json`)

Set `"default_provider"` in `~/.taskboard/config.json` to `"auto"` (default) or pin any specific provider (`"codex"`, `"agy"`, `"claude"`, `"gemini"`, `"opencode"`, `"ollama"`, `"custom"`). You can also set `"default_engine"` per specialist agent in `~/.taskboard/config/agents.json`.

---

## 8. Optional: 24/7 Remote Brain Host (Mac mini or Linux Server over SSH)

By default, TaskBoard runs everything locally on your MacBook (`~/.taskboard` + local LaunchAgent `dev.taskboard.autopilot`). If you have an always-on second machine (like a Mac mini on Tailscale) and want background agents running even when your laptop is closed:

1. Install this repo and run `./scripts/setup.sh --skip-launch` on the remote host.
2. Verify passwordless SSH works from your MacBook (`ssh my-brain-host hostname`).
3. Edit `~/.taskboard/config.json` on your MacBook:
   ```json
   "remote": {
     "enabled": true,
     "host": "my-brain-host",
     "user": "your-remote-user",
     "tailscale_ip": "100.x.y.z",
     "tailscale_dns": "my-brain-host.your-tailnet.ts.net",
     "brain_home": "~/.taskboard"
   }
   ```
4. TaskBoard switches to hardened multi-route SSH failover (with stale ControlMaster eviction and Tailscale fallback) and mirrors decisions, projects, and learned DNA cleanly.

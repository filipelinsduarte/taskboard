# Connecting External Tools to TaskBoard

TaskBoard works 100% locally out of the box with SQLite and your installed AI coding agents. Every external connection below is optional and stores credentials privately in your macOS Keychain (`dev.taskboard.*`).

Open **Settings -> Connections (`Cmd+,`)** inside TaskBoard to configure any of the integrations below.

---

## 1. Gmail (Direct Drafts & Sending + Auto-Reconciliation)

1. Open [Google Cloud Console](https://console.cloud.google.com/) and create or pick a project.
2. Enable the **Gmail API** (and optionally **Google People API** for contact autocomplete).
3. Configure the OAuth Consent Screen (External -> Testing -> add your Gmail address as a Test User).
4. Create an **OAuth Client ID** of type **Desktop app** and download the JSON credentials.
5. In TaskBoard -> **Settings -> Connections -> Gmail**, import the Desktop OAuth JSON and click **Connect Gmail** to complete the browser sign-in.
6. Verify from Terminal:
   ```bash
   ~/Applications/TaskBoard.app/Contents/MacOS/TaskBoard --selftest-gmail-ready
   ```

TaskBoard will also automatically poll recent sent/inbound metadata every 5 minutes (read-only) so threads you reply to directly in Gmail automatically update their card status.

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

## 3. Slack (Multi-Workspace Send & Deep Links)

TaskBoard automatically reads non-secret workspace metadata from Slack Desktop (if installed) for accurate `slack://` deep links. To send approved Slack drafts directly from TaskBoard:

1. Go to [api.slack.com/apps](https://api.slack.com/apps) -> **Create New App** -> **From scratch**.
2. Pick the Slack workspace you want to connect.
3. Under **OAuth & Permissions -> User Token Scopes**, add:
   - `chat:write`
   - `channels:read`
   - `groups:read`
   - `im:read`
   - `im:write`
   - `mpim:read`
   - `users:read`
4. Click **Install to Workspace** and copy the **User OAuth Token** (`xoxp-...`).
5. In TaskBoard -> **Settings -> Connections -> Slack**, click **Connect workspace** and paste the token. TaskBoard runs `auth.test`, checks `chat:write`, and saves the token in macOS Keychain (`dev.taskboard.slack`).

Repeat for any additional Slack workspaces you use.

---

## 4. Notion (Optional Two-Way Task Database Sync)

TaskBoard runs natively on SQLite (`~/Library/Application Support/TaskOS/tasks.sqlite3`) without Notion. If you also want two-way sync with a Notion database:

1. Go to [notion.so/profile/integrations](https://www.notion.so/profile/integrations) and create an **Internal Integration**.
2. Grant **Read content**, **Update content**, and **Insert content**.
3. Share your Notion tasks database with the integration (open database -> `...` -> **Connections** -> select your integration).
4. In TaskBoard -> **Settings -> Connections -> Notion**, paste the integration token (`ntn_...` or `secret_...`) and select/paste your database ID.

Expected Notion properties (auto-mapped by `NotionSchema.swift`):
- Title property (`Commitment` or `Name`)
- `Status` (`Needs me`, `In progress`, `Agent review`, `Waiting`, `Done`, `Archived`)
- Optional: `Origin`, `Kind`, `Client`, `Person`, `Due`, `Priority`, `Source URL`

---

## 5. Fireflies.ai (Optional Meeting Transcripts)

1. Copy your API key from [app.fireflies.ai/integrations/custom/fireflies](https://app.fireflies.ai/integrations/custom/fireflies).
2. Open TaskBoard -> **Settings -> Connections -> Fireflies** and paste your API key. It is stored in macOS Keychain (`dev.taskboard.fireflies`).

---

## 6. Optional: 24/7 Remote Brain Host (Mac mini or Linux Server over SSH)

By default, TaskBoard runs everything locally on your MacBook (`~/.taskboard`). If you have an always-on second machine (like a Mac mini on Tailscale) and want background agents running 24/7:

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
4. TaskBoard automatically switches to hardened multi-route SSH failover (with stale ControlMaster eviction and Tailscale fallback) and mirrors decisions, projects, and learned DNA cleanly.

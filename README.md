# Hotswitch – account switcher for the Claude Desktop app (Windows)

**Switch the Claude Desktop app between several Claude accounts with one click – no signing in again, no 2FA every time.**
Like the account switcher in the Claude iPhone/iPad app, but for **Claude Desktop on Windows**. You can even **take the current Claude Code session along** to the other account: same chat, same working folder, same history.

> ⚠️ **Unofficial.** Not made by, affiliated with or endorsed by Anthropic. It works with internal files and links of the Claude Desktop app that can change with any update. Use at your own risk and respect [Anthropic's terms](https://www.anthropic.com/legal/consumer-terms) for your accounts.

<p align="center">
  <img src="docs/accounts-button.png" alt="Claude Desktop prompt box: bottom right, next to the model name, the 'Accounts' button" width="720"><br>
  <em>Where to find it: the <b>Accounts</b> button, bottom right under the prompt, next to the model name. Click it to see your accounts above the prompt.</em>
</p>

## What it does

| | |
|---|---|
| **Switch accounts** | One click on another account: Claude Desktop restarts for a moment, signed in to that account. |
| **Transfer this session** | Switches *and* opens the current Claude Code session in the other account – the whole chat, tool calls and context, via the app's own `claude://resume` link. **Artifacts and sent files come along:** the ones this session published are saved before the switch and published again in the new account, files Claude sent are sent again, and the chat gets a note with the new links. |
| **Add account** | Signs out once so you can sign in to the next account (Google, e-mail link, …). It is saved automatically on the next switch. |
| **Remove** | ✕ next to an account, with a confirmation. The signed-in account cannot be removed. |
| **Your language, your theme** | Texts in 17 languages (follows Claude's language setting); colors follow light/dark mode. |
| **Safe** | Knows each login by its account id, keeps a snapshot and rolls back if a switch fails, runs one switch at a time. Logins never leave your PC. |

Typical use: two Claude Pro subscriptions (e.g. personal and work) on one Windows PC with the Claude Desktop app.

## Install

**Requirements:** Windows 10/11, the [Claude Desktop app](https://claude.ai/download) (Microsoft Store or classic installer) with a paid plan that has Claude Code (Pro/Max/Team), PowerShell 7 (the installer offers to install it).

### Option A – click

1. [Download this repository as ZIP](https://github.com/HannesKapsch/claude-hotswitch/archive/refs/heads/main.zip) and unpack it.
2. Double-click **`install.cmd`**.
3. Quit Claude Desktop completely and open it again.

### Option B – one line in a terminal Claude Code session

```
/plugin install hotswitch --marketplace HannesKapsch/claude-hotswitch
```

Answer `y` to add the marketplace, then pick the user scope. Or from a shell:

```bash
claude plugin marketplace add HannesKapsch/claude-hotswitch
```
```bash
claude plugin install hotswitch@hotswitch
```

### Option C – let your AI agent do it

Tell Claude Code (or any coding agent with a shell): *“Install Hotswitch from github.com/HannesKapsch/claude-hotswitch.”* Step-by-step instructions for agents are in [AGENTS.md](AGENTS.md).

## First use

1. Open a **Code** session in Claude Desktop and send a message (plugins only run inside a started session).
2. Bottom right, next to the model name: click **👤 Accounts**.
3. Click **+ Add account** – Claude restarts signed out. Sign in to your second account (the last time you need 2FA).
4. Click **👤 Accounts** again and click your first account. Both are saved now.

<p align="center">
  <img src="docs/account-list.png" alt="The opened account list above the prompt, every part numbered and explained: active account, switch, Transfer this session, remove, Add account, the Accounts button" width="760"><br>
  <em>The account list (illustration, account names are examples).</em>
</p>

From then on: **👤 Accounts → click an account.** Or **Transfer this session →** to continue the current chat in the other account (e.g. when you move a task from your personal to your work account).

Commands: `/account` (show/hide), `/account list`, `/account <name>`, `/account transfer <name>`, `/account new`, `/account label <name> <text>`, `/account delete <name>`, `/account help`.

## How it works

Claude Desktop keeps its sign-in in two places inside its data folder: the cookie database `Network\Cookies` and the login entries in `config.json` (`oauth:tokenCache`, `oauth:tokenCacheV2`, `lastKnownAccountUuid`). Everything else – settings, Claude Code sessions, chats on disk – is the same for every account.

Hotswitch saves exactly those login parts per account (in `%USERPROFILE%\.claude-hotswitch\profiles` – deliberately outside AppData, which the Microsoft Store build of Claude virtualizes for its child processes) and swaps them:

1. The plugin (a Claude Code *mod*: a hooks module that draws the button and the list) starts `scripts\launch.ps1` detached via WMI, so it survives Claude closing.
2. `scripts\hotswitch.ps1` closes Claude Desktop (the cookie file is locked while it runs), saves the signed-in login under its account (matched by account id), puts the target account's login in place – with a snapshot and rollback – and starts Claude again through a `claude://` link (`claude://code/new`, or `claude://resume?session=<id>` for a transfer).
3. `scripts\whoami.ps1` reads the name shown bottom-left (“Name · Pro”) via Windows UI Automation to label accounts – no screenshots, no credentials.

Sessions are shared between accounts: the transcript lives in `~/.claude/projects/…/<session-id>.jsonl`; a transfer only makes the other account's sidebar import it.

**Carrying artifacts and files over.** Artifacts are private to the account that published them, and files Claude sent are uploaded under that account – the other account cannot open either. Nothing of one account is ever read with the other's login. Instead, on *Transfer this session*:

1. `hotswitch.ps1 carry scan` finds the artifacts this session **published or edited** (not ones it only opened or listed) and the files it sent.
2. The plugin reads those artifacts through the signed-in account's own artifacts connection (no model turn, so it works even when that account's usage limit is reached; artifacts the account does not own are skipped) and saves them in `%USERPROFILE%\.claude-hotswitch\carry\<session-id>`.
3. After the switch, signed in to the new account, it publishes them again, sends the files again, and adds a note with *old link → new link* to the chat so Claude uses the new ones.
4. A ledger per session remembers which account already has a copy: going back and forth never duplicates anything.

**The session's desktop state comes along too.** The app's own resume link would import the session into the other account as a bare CLI transcript – without its task list, the desktop app's prompt additions, effort, star and the like. So, while Claude is closed, `hotswitch.ps1` copies the session's full local entry (`claude-code-sessions\<account>\<organization>\local_*.json`) into the target account, minus the fields that belong to an account (Remote Control, connectors), and the resume link then opens it as it was. The login swap also carries the account's organization (`lastActiveOrgUuid`), so sessions are filed under the right one.

## Limits

- **Windows only.** Tested with the Microsoft Store version of Claude Desktop; the classic installer is supported but less tested.
- **Restart on every switch** (a few seconds). A running answer stops.
- The **Accounts** button lives in the prompt footer, which gives plugins an 18 px line – so it is small. The app's own account menu cannot be extended by plugins.
- The button appears in a **Code session after its first message**, not on the empty start screen.
- Normal claude.ai chats are not Claude Code sessions and cannot be transferred.
- **Claude's thinking comes along as text:** the API drops thinking blocks written under another organization, so Claude Code shows a notice after a transfer. Hotswitch leaves the blocks as they are and writes the whole conversation with Claude's readable thinking (also what was compacted, without tool output) to `carry\<session>\history.md`. Your first message in the new account brings Claude its latest thinking (up to 8,000 characters) and the path of that file, with the advice to search it when a detail matters instead of reading all of it. If the file is not ready yet, the message waits for it. This costs the old account nothing, so it works at the usage limit too. Readable thinking can be shorter than the original. In addition, Hotswitch adds a short note to the system prompt of every session: Claude states decisions that matter, with the why and what was ruled out, in one or two sentences of its normal answers.
- **Progress:** a bar above the prompt shows what a transfer is doing, before the restart and after it.
- **Switched from a different chat?** Claude catches up in the same way when you open a session that was last answered under the other account.
- **No Accounts button?** It is drawn by the session's own process. After rewinding a chat the app stops that process until your next message; switch from any other chat meanwhile.
- **Remote Control history stays with the old account:** after a transfer, other devices show only the messages from then on (Claude's own safeguard between accounts).
- **The title comes along to Remote Control:** Claude Code does not read titles a conversation got under another account, so Remote Control would name a moved session "Chat on <PC>" or after its next message. Hotswitch notes the title on transfer and sets it again through Claude Code's own rename path: a `SessionStart` hook (`scripts/title-hook.ps1`, exits at once unless a title waits) on every start of the session, and again on the first message after each start. So it also comes back when Remote Control is turned on later. Once the title is changed (by you or the app), or after 14 days, Hotswitch leaves it alone. The carried title is also marked as chosen by you, so it is not taken for a mere suggestion.
- Carried-over artifacts get **new links** in the new account. An artifact edited after it was carried updates the other account's copy on the next transfer. Only the page is carried: multi-file artifacts (own CSS/JS/image files), an artifact's icon, database and capabilities are not – the note in the chat lists what was left out.
- Built on undocumented internals of Claude Desktop: an update can break it. Please open an issue.

## Uninstall

```bash
powershell -NoProfile -ExecutionPolicy Bypass -File uninstall.ps1
```

Add `-RemoveSavedLogins` to also delete `%USERPROFILE%\.claude-hotswitch` (and the folder 1.0.x used, `%LOCALAPPDATA%\claude-hotswitch`).

## Development

```bash
pwsh -NoProfile -File tests/run-tests.ps1
claude plugin test .
```

83 checks on fake data (dummy tokens, a fake `config.json`, a fake transcript and session entries): switching, signing in by hand, unsaved accounts with equal names, broken saved logins, rollback after a failure mid-switch, the run lock, transfers, deleting, labels, an empty start, the carry-over scan and its steps, carrying the session entry, the organization and the title, log size. The plugin itself is `hooks/register.tsx`; texts are in `i18n/` (English source `en.json`, all languages `all.json`, embedded between `BEGIN STRINGS` / `END STRINGS`).

## Keywords

Claude Desktop account switcher · switch Claude accounts · multiple Claude accounts · Claude multi-account Windows · two Claude Pro accounts · Claude Code plugin / mod · Claude Desktop hotswitch · Claude login switcher · continue Claude Code session in another account

## License

[MIT](LICENSE) © Hannes Kapsch

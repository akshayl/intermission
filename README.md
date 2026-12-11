# Intermission

**Send your Claude Code sessions a prompt before saving, then restore them after Ghostty restarts.**

Intermission lives in your Mac's menu bar. Click it, or press ⇧⌘I, to open a window of your tabs. Save All sends each Claude Code session on your Mac the prompt you set in Settings, such as "Update NOTES.md, then commit your work", waits until it's done, and closes it. After the restart or the update, Restore All restores every tab, in order, each with its own session.

![The Intermission window: open tabs with Restart and Save, and the saved tabs below](docs/menu.png)

- **Save All** sends your prompt to each Claude Code session on your Mac, saves it once it's done, and tells you when it's safe to quit Ghostty.
- **Named sets:** Save All asks for a name. The same name replaces that set; a new name keeps another. Click a set's name to rename it.
- **Restore All** restores the same tabs, in the same order, with the same sessions. Open a set to see its tabs and restore just one.
- **Recaps:** the chevron after a Claude Code session shows its latest recap, so you can see what each one was doing.
- **Restart** restarts a session in its tab, for a new version of Claude Code or a new MCP server.
- **Session status:** you see which sessions are thinking, ready, or need you.
- **Autosave** records your tabs as you work. Restore All can restore them even if you didn't use Save All.
- **Remote tabs** are disconnected and joined again. What you run there carries on if it's in something like tmux, as it would when you close your laptop. Work tied to a plain ssh connection ends with it. No prompt is sent to remote sessions.

## Install

Paste this into Claude Code to download the source and build Intermission on your Mac:

```text
Install Intermission for me. Clone https://github.com/akshayl/intermission at tag v0.1.2
into ~/intermission, read SETUP.md there, and follow it. Show me what you're about to
change before you change it, and stop whenever you need me.
```

You need macOS 13 or later, [Ghostty](https://ghostty.org) 1.4 or later, Claude Code, and Apple's Command Line Tools. Setup checks for all of them first. Setup doesn't require an administrator password.

Prefer to do it yourself? `scripts/setup.sh check`, then `scripts/setup.sh install`.

Then write the prompt your Claude Code sessions get before they're saved: in Intermission, Settings → Before Saving. Until you turn that on, sessions are saved as they are, with no prompt.

## Customize Intermission

You have the source. Ask Claude Code to change the appearance or add support for the command you use to join your servers. [CUSTOMIZE.md](CUSTOMIZE.md) explains how the source is organized and how to test your changes and keep them when you update Intermission.

## How it stays safe

- **It never forces a session on your Mac to close.** It only closes one that has finished working, uses Claude Code's normal exit, and checks that it closed. If one is still busy, it's left running and you're told.
- **It restores the exact session,** never by a tab's name or folder.
- **It won't open a session twice.** It checks what's open before each tab. If Ghostty doesn't confirm a tab, it stops and tells you.
- **Before restoring a session or rejoining a remote tab, it checks that the destination is the expected shell.**
- **Intermission stores your saves and settings on your Mac:** `~/Library/Application Support/Intermission` holds your saves and settings; `~/Library/Logs/Intermission` holds the log. The sessions themselves stay where Claude Code keeps them.

## What it doesn't do

- **Codex:** its tabs are shown, but can't be saved yet. They're restored as plain shells.
- **Split panes:** a split tab is restored with the pane you used last.
- **Other programs** you were running aren't restarted; their tabs are restored as shells in the same folder.
- **Claude Code's background sessions** aren't saved.

Built and tested with Claude Code 2.1.336 and Ghostty 1.4.0, on macOS 26.6 and 27.2. Changes to how Claude Code or Ghostty reports sessions may require an Intermission update.

## License

[MIT](LICENSE). Intermission isn't connected with Anthropic, OpenAI or Ghostty. Their names and icons are theirs; the app shows the icons of the apps already on your Mac.

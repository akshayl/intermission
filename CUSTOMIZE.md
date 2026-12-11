# Making Intermission yours

Try a setting first. Change the code when no setting does what you want.

## Settings

The look of the status marks and Open at login are chosen in the app. Everything else is in `~/Library/Application Support/Intermission/settings.json`, which needs only what differs from the defaults:

```json
{
  "providers": {
    "claude": { "enabled": true, "instruction": "Write where you got to in NOTES.md.", "timeoutMinutes": 30 }
  },
  "rejoinCommands": ["work"]
}
```

- **`providers.claude`:** your prompt (`instruction`), whether it's on, and how many minutes to wait for a session to finish it.
- **`menuShortcut`:** the keys that open the window, ⇧⌘I unless changed. Set it in Settings → General.
- **`rejoinCommands`:** your own commands that join a session on another machine, by name alone. A tab running `work api` is then shown as remote, disconnected when saved, and joined again with the same command. Intermission types these commands, so list only ones that do nothing but join something that keeps running without you.

Keep a copy of the file before editing it by hand.

**Icons for the agents:** put `Claude.png` or `OpenAI.png` in `Assets/` and install again. Git ignores them.

## Changing the code

1. **Work on your own branch,** so new versions can be taken without losing anything: `git switch -c mine`
2. **Make the change and a test for it.**
3. **Run the tests:** `scripts/test.sh`. They have a home folder of their own and don't touch your tabs, settings or saves. `scripts/test.sh --render FOLDER` also draws every state of the window as pictures, which is the quickest way to judge a visual change.
4. **Commit it,** so the installed app can be traced to its source.
5. **Install it:** `scripts/setup.sh install`. The app it replaces is kept, and `scripts/setup.sh rollback` puts it back.

macOS may ask again whether Intermission may control Ghostty, because it's a newly built app.

| To change | Look in |
| --- | --- |
| The window | `Sources/SessionPanel.swift` |
| The thinking, ready and needs-you marks | `Sources/Marks.swift` |
| The settings window | `Sources/SettingsRedesign.swift`, `Sources/Settings.swift` |
| How one session is saved, restarted and restored | `scripts/session_control.py` |
| Save All, Restart All and remote tabs | `Sources/Pause.swift` |
| Restore All | `Sources/Restore.swift` |
| What is remembered about your tabs | `Sources/Workspace.swift`, `Sources/SaveWorkspace.swift` |
| Reading tabs and recognising agents | `Sources/Inventory.swift`, `Sources/Providers.swift` |

In the code, pause and resume are the older words for save and restore.

**The checks around closing and opening sessions look repetitive.** Each one is there because something went wrong without it: a session closed while still working, a tab opened twice, a command typed into the wrong program. The tests describe those cases. If one fails after your change, rethink the change rather than the test.

## Taking a new version

1. **Start clean.** On your own branch, `git status --short` must print nothing. Commit anything it lists.
2. **Mark where you were:** `git tag before-X.Y.Z`, naming the version you're about to take.
3. **Look first.** `git fetch --tags`, then `git log --oneline HEAD..vX.Y.Z`. Read that version's release notes for anything about saved data.
4. **Copy the data.** Quit Intermission first (⌘Q in its window), because it keeps noting open tabs while it runs. Then `ditto ~/Library/Application\ Support/Intermission ~/intermission-data-before-X.Y.Z`. If that folder is already there from an earlier try, use another name.
5. **Merge:** `git merge vX.Y.Z`. If Git reports a conflict, stop the update and review the conflicting changes before continuing. If a coding agent is updating for you, have it explain the conflict and wait for your choice. `git merge --abort` cancels the merge.
6. **Test:** `scripts/test.sh`. If it fails, don't install. Fix it, or undo the merge with `git reset --hard before-X.Y.Z`.
7. **Install:** `scripts/setup.sh install`
8. **Try it:** save and restore one tab. If something's wrong, `scripts/setup.sh rollback` brings back the app from before, and `git reset --hard before-X.Y.Z` the source.
9. **When it works,** `git tag -d before-X.Y.Z`, and delete the copy.

Rolling back changes the app, not your settings and saved tabs. If a version's notes say it stores them differently, put the copy back too: quit Intermission, move `~/Library/Application Support/Intermission` aside, `ditto` the copy into its place, and open Intermission again. Tabs saved since the copy was made won't be in it.

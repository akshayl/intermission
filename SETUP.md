# Set up Intermission

Installs Intermission from this folder and gets it working with the user's Ghostty tabs. Work through the steps in order. Before any step that changes something on the Mac, say what it will change and wait for the user to agree.

The folder stays where it is after setup: changes and updates are made here.

## 1. Read the setup script

Read `scripts/setup.sh` before running it. It is the only thing that installs anything:

- builds the app from this folder and installs it as `~/Applications/Intermission.app`;
- keeps the app it replaces in `~/Library/Application Support/Intermission`, beside Intermission's saves and settings;
- downloads nothing, needs no administrator password, and doesn't change Ghostty's configuration.

If what you read doesn't match this, stop and tell the user.

## 2. Check the requirements

```sh
scripts/setup.sh check
```

This changes nothing. For each item marked MISSING, tell the user what it is and how to install it, and let them decide. Apple's Command Line Tools install with `xcode-select --install`, which opens a window the user has to accept.

If the check says Ghostty may reopen empty tabs, tell the user:

> Ghostty's own restore and Intermission's would both bring tabs back after a restart. I can add `window-save-state = never` to your Ghostty configuration to turn Ghostty's off.

Change the configuration only if they agree, and show them the line.

## 3. Install

```sh
scripts/setup.sh install
```

Safe to run again, including after a failure or an interruption. If Intermission is running, it is asked to quit first; if a save or restore is under way, the install refuses and changes nothing. Tell the user, and try again once it has finished.

## 4. Allow Intermission to control Ghostty

You can't click macOS permission dialogs. Tell the user:

> Click Intermission in the menu bar: two bars in square brackets. macOS will ask whether Intermission may control Ghostty. Click **Allow**. It needs this to see your tabs and type into them.

If they clicked Don't Allow: System Settings → Privacy & Security → Automation → Intermission → Ghostty.

Check: the menu now lists their open tabs. If not, see "If something is wrong".

## 5. Choose the prompt

The prompt is sent to each local Claude Code session when it is saved. Intermission waits until the session has finished, then closes it. Ask the user what it should be.

- If they already end sessions with a skill or a habit of their own, suggest using that.
- Otherwise suggest: "Write where you got to, what's next and anything unfinished in NOTES.md in this project."
- The same prompt goes to every session, so it has to make sense in all their projects, and in a session with nothing to write up.
- They can leave it off. Sessions are then saved as they are, and the same session still comes back.

Show them the exact words before setting anything. Then either set it in `~/Library/Application Support/Intermission/settings.json` (see CUSTOMIZE.md), or tell them to set it in Settings → Before Saving → **Run a wrap-up instruction**, typing it under **Instruction**.

## 6. Remote tabs

Ask whether they work on other machines from Ghostty. If they do, tell them:

> Saving a remote tab disconnects it. Work there carries on only if it runs in something that outlives the connection, such as tmux or screen.

Tabs joined with ssh, mosh, et and `tmux attach` are recognised. If they join with a command of their own, say `work`, add its name to `rejoinCommands` (see CUSTOMIZE.md).

## 7. Start at login

Ask whether Intermission should start at login. If so, tell them: System Settings → General → Login Items & Extensions → **+** → Intermission, in the Applications folder in their home folder.

## 8. See it work

Never save the session you are running in: saving closes it. Use a new one:

1. Ask the user to open a new Ghostty tab, start `claude`, and say something to it.
2. Ask them to click Save on that tab in Intermission. If a prompt is set, the session follows it first, which can take a few minutes, and waits if Claude asks them something. Then it closes and its dot turns grey.
3. Ask them to click Restore. The same session should come back in the same tab.

Tell the user what you saw work and what wasn't tried. Save All and Restore All do the same for every tab.

## If something is wrong

- **The menu says it can't reach Ghostty:** the permission in step 4.
- **A tab isn't recognised:** `claude agents --json` should list that session.
- **What Intermission did, and when:** `~/Library/Logs/Intermission/intermission.log`
- **Go back to the app from before an update:** `scripts/setup.sh rollback`
- **Uninstall:** quit Intermission from its menu, then delete `~/Applications/Intermission.app`. Its saves and settings are in `~/Library/Application Support/Intermission`. Deleting that folder loses any saved tabs, so restore them first. The sessions themselves belong to Claude Code and stay.

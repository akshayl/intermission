#!/usr/bin/env python3
"""Saves, restarts and restores one session. Nothing here assumes a particular setup.

stdout is a stream of snapshots for the native UI. Pause wraps up and exits
under one operation lock. Read-only discovery uses provider metadata. Agent
completion is a report; checkpoint and process identity are verified separately.
"""
import argparse
from contextlib import contextmanager
import datetime
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import time
import uuid

ROOT = Path(os.environ.get("INTERMISSION_DATA_DIR", str(Path.home() / "Library/Application Support/Intermission")))
CLAUDE_ROOT = Path(os.environ.get("CLAUDE_CONFIG_DIR", str(Path.home() / ".claude")))
UUID = re.compile(r"^[a-fA-F0-9-]{36}$")


class Attention(Exception):
    pass


class PreflightAttention(Attention):
    """No operation started; leave any previous record byte-for-byte intact."""


class IdentityChanged(Attention):
    """The terminal now holds a different session or process: never transient."""


def run(args, timeout=12, **kwargs):
    try:
        result = subprocess.run(args, capture_output=True, text=True, timeout=timeout, **kwargs)
    except (OSError, subprocess.TimeoutExpired) as e:
        raise Attention(f"That didn’t work: {e}") from e
    if result.returncode:
        message = (result.stderr or result.stdout or "That didn’t work.")[-1200:].strip()
        # AppleScript wraps its errors: "123:140: execution error: … (-2700)".
        wrapped = re.fullmatch(r"\d+:\d+: execution error: (.*?)(?: \(-?\d+\))?", message, re.S)
        raise Attention(wrapped.group(1) if wrapped else message)
    return result.stdout


def read_settings():
    """The settings, or the defaults on a Mac where none were saved yet."""
    path = ROOT / "settings.json"
    return {"version": 1, "providers": {}, **(read_json(path) if path.exists() else {})}


def read_json(path):
    try:
        return json.loads(Path(path).read_text())
    except (OSError, ValueError) as e:
        raise Attention(f"Couldn’t read {Path(path).name}.") from e


def write_json(path, data):
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    temp = path.with_name(path.name + "." + uuid.uuid4().hex + ".tmp")
    with temp.open("x") as f:
        os.chmod(temp, 0o600)
        json.dump(data, f, ensure_ascii=False, indent=2)
        f.flush()
        os.fsync(f.fileno())
    os.replace(temp, path)


def process(pid):
    if not isinstance(pid, int) or pid <= 0:
        raise Attention("Nothing is running in this tab.")
    env = {**os.environ, "TZ": "UTC", "LC_ALL": "C"}
    result = run(["/bin/ps", "-p", str(pid), "-o", "ppid=,tty=,lstart=,comm="], env=env).strip()
    fields = result.split(None, 7)
    if len(fields) != 8:
        raise Attention("Something else is running in this tab now.")
    return {"pid": pid, "parent": int(fields[0]), "tty": "/dev/" + fields[1],
            "start": " ".join(fields[2:7]), "command": fields[7].strip()}


def ghostty_surface(surface_id, missing_ok=False):
    if not UUID.fullmatch(surface_id):
        raise Attention("This tab couldn’t be identified.")
    source = '''ObjC.import('Foundation');
function run(argv) {
 const a = Application('com.mitchellh.ghostty');
 if (!a.running()) return 'null';
 for (const w of a.windows()) for (const t of w.tabs()) for (const p of t.terminals()) {
   if (p.id() === argv[0]) return JSON.stringify({id:p.id(), pid:p.pid(), tty:p.tty(),
     cwd:p.workingDirectory(), tabID:t.id(), windowID:w.id(), name:t.name(),
     nameOverride:(function() { try { return t.nameOverride() || ''; } catch (e) { return ''; } })()});
 }
 return 'null';
}'''
    surface = json.loads(run(["/usr/bin/osascript", "-l", "JavaScript", "-e", source, surface_id]))
    if surface is None and not missing_ok:
        raise Attention("This tab is no longer open.")
    return surface


# Claude Code's own activity marks at the start of a title (as the menu's
# Swift side drops them); never kept in a title Intermission sets.
CLAUDE_TITLE_MARKS = set("✳✢✶✻✽·◐◓◑◒")


def resume_title(name_override):
    """The title a resumed tab is given: only a title the user set on the
    original tab, and without Claude's leading activity mark; otherwise none,
    so the program running there names the tab."""
    title = (name_override or "").strip()
    if len(title) > 1 and title[0] in CLAUDE_TITLE_MARKS and title[1] == " ":
        title = title[2:].strip()
    return title


def create_resume_terminal(identity, name_override=None):
    # A fresh shell, not an injected resume command. Only the returned terminal
    # may receive input, after its foreground shell has been recorded/verified.
    source = '''on run argv
with timeout of 15 seconds
tell application id "com.mitchellh.ghostty"
set config to new surface configuration
set initial working directory of config to item 1 of argv
if (count of windows) is 0 then
    set newWindow to new window with configuration config
    set newTab to selected tab of newWindow
else
    set targetWindow to first window
    repeat with w in windows
        if id of w is (item 2 of argv) then set targetWindow to w
    end repeat
    -- Ghostty inserts after the selected tab unless configured otherwise.
    -- Select the last tab for this restore only; leave global settings alone.
    set previousTab to selected tab of targetWindow
    set endTab to last tab of targetWindow
    select tab endTab
    try
        set newTab to new tab in targetWindow with configuration config
    on error errorText number errorNumber
        try
            if id of selected tab of targetWindow is id of endTab then select tab previousTab
        end try
        error errorText number errorNumber
    end try
end if
if (item 3 of argv) is not "" then set name override of newTab to item 3 of argv
return id of first terminal of newTab
end tell
end timeout
end run'''
    ident = run(["/usr/bin/osascript", "-e", source, identity["cwd"],
                 identity["surface"].get("windowID", ""), resume_title(name_override)], timeout=20).strip()
    if not UUID.fullmatch(ident):
        raise Attention("The new tab couldn’t be found, so nothing was restored. Check Ghostty.")
    return ident


def resume_tab_position(surface_id):
    # Position is a preference, not an identity check. A concurrent new tab must
    # not prevent restoring into our separately verified terminal.
    source = '''function run(argv) {
 const a = Application('com.mitchellh.ghostty');
 for (const w of a.windows()) {
   const tabs = w.tabs();
   for (const t of tabs) for (const p of t.terminals()) {
     if (p.id() === argv[0]) return t.index() === tabs.length ? 'last' : 'not-last';
   }
 }
 return 'missing';
}'''
    return run(["/usr/bin/osascript", "-l", "JavaScript", "-e", source, surface_id]).strip()


def current_surface_id(op):
    return op.data.get("terminalID", op.data["surfaceID"])


def executable(name):
    import shutil
    found = shutil.which(name)
    if found:
        return found
    for path in [Path.home() / ".local/bin" / name, Path("/opt/homebrew/bin") / name, Path("/usr/local/bin") / name]:
        if path.is_file() and os.access(path, os.X_OK):
            return str(path)
    raise Attention(f"{name} couldn’t be found on this Mac.")


class ClaudeAdapter:
    name = "claude"

    @staticmethod
    def identify(surface):
        proc = process(surface["pid"])
        if not re.fullmatch(r"/dev/tty[^/\s]+", proc["tty"]) or proc["tty"] != surface["tty"] or Path(proc["command"]).name != "claude":
            raise Attention("Claude is no longer running in this tab.")
        binary = executable("claude")
        live = json.loads(run([binary, "agents", "--json"]))
        candidates = [item for item in live if item.get("pid") == proc["pid"]]
        if len(candidates) != 1:
            raise Attention("Claude doesn’t list this session as running. Try again in a moment.")
        status = candidates[0]
        session_id = status.get("sessionId", "")
        if not UUID.fullmatch(session_id) or status.get("kind") != "interactive":
            raise Attention("Intermission can’t save this kind of Claude session.")
        if sum(r.get("sessionId") == session_id and r.get("kind") == "interactive" for r in live) != 1:
            raise Attention("This session is open in more than one tab. Close the extra one, then save.")
        process_epoch = datetime.datetime.strptime(proc["start"], "%a %b %d %H:%M:%S %Y").replace(tzinfo=datetime.timezone.utc).timestamp()
        registered_after = float(status.get("startedAt", 0)) / 1000 - process_epoch
        # The supported CLI owns identity and state. Optional native metadata
        # supplies the version-specific peer address and additional PID evidence.
        try:
            meta = read_json(CLAUDE_ROOT / "sessions" / f"{proc['pid']}.json")
        except Attention:
            meta = {}
        if meta:
            if (meta.get("pid") != proc["pid"] or meta.get("sessionId") != session_id
                    or " ".join(str(meta.get("procStart", "")).split()) != proc["start"]
                    or meta.get("entrypoint") != "cli" or meta.get("pidDomain") != "darwin"):
                raise Attention("Claude’s own record doesn’t match this tab, so nothing was changed.")
        # Claude's own record of this process's start, to the second (checked above), is
        # stronger evidence against a reused PID than a short gap. Only without it does
        # the gap between the process starting and Claude registering have to be short:
        # a script that waits and then execs claude keeps its own, earlier start.
        if registered_after < 0 or (not meta and registered_after > 10):
            raise Attention("Claude’s start time doesn’t match this tab, so nothing was changed.")
        cwd = status.get("cwd", "")
        if not Path(cwd).is_absolute():
            raise Attention("Claude didn’t say which folder this session is in.")
        matches = list((CLAUDE_ROOT / "projects").glob(f"*/{session_id}.jsonl"))
        if len(matches) != 1:
            raise Attention("This session’s history couldn’t be found.")
        return {"provider": "claude", "providerVersion": meta.get("version"), "sessionID": session_id, "pid": proc["pid"],
                "processStart": proc["start"], "shellPID": proc["parent"], "cwd": cwd,
                "transcript": str(matches[0]), "executable": binary,
                "socket": meta.get("messagingSocketPath"), "status": status.get("status"),
                "waitingFor": status.get("waitingFor"), "surface": surface}

    @staticmethod
    def check(identity, idle=False):
        current = ClaudeAdapter.identify(ghostty_surface(identity["surface"]["id"]))
        for key in ["sessionID", "pid", "processStart"]:
            if current[key] != identity[key]:
                raise IdentityChanged("Another session is in this tab now, so this stopped.")
        if idle and current["status"] != "idle":
            raise Attention("Claude is still working or waiting for you. Open the tab to continue.")
        return current

    @staticmethod
    def deliver(identity, instruction, request_id, output_file):
        ClaudeAdapter.check(identity, idle=True)
        socket = identity.get("socket")
        if not socket or not Path(socket).is_socket():
            raise Attention("This Claude session can’t receive the wrap-up instruction.")
        note = (
            f"The user clicked Save in Intermission for this session, {identity['sessionID']}. "
            f"Request {request_id}. This passes on the user's configured wrap-up instruction, "
            "not a request to broaden it. If this is not the same session, do nothing.\n\n"
            f"Wrap-up instruction:\n{instruction}\n\n"
            "Carry out that instruction under your existing permissions and instructions. "
            "Do not exit, suspend yourself, or change permissions. Report concrete progress as you work. "
            "If blocked, explain what the user needs to do. When finished, summarize what you did "
            "and anything incomplete. Only if wrap-up is complete and no background work or "
            'approval remains, end your final reply with a separate line: "Ready to close." '
            'Otherwise end it with a separate line: "I need your help before saving." '
            "Do not include the request ID or any machine-readable completion code in your reply. "
            "Intermission will preserve this session and exit normally after your completed turn."
        )
        prompt = ("Deliver one message with your SendMessage tool. Do not edit, execute or inspect files. "
                  f"Set to to {json.dumps('uds:' + socket)} and message to exactly {json.dumps(note)}. "
                  "Do not send it a second time. Report the delivery result.")
        # Uses Claude's own peer messaging; terminal drafts are not touched.
        # The target transcript, not the sender's prose, establishes receipt.
        out = output_file.open("w")
        try:
            sender = subprocess.Popen([identity["executable"], "-p", "--model", "haiku",
                "--no-session-persistence", "--tools", "SendMessage,ToolSearch",
                "--allowedTools", "SendMessage", "--output-format", "json"],
                stdin=subprocess.PIPE, stdout=out, stderr=out, text=True, cwd=str(ROOT))
            sender.stdin.write(prompt)
            sender.stdin.close()
            return sender
        finally:
            out.close()


ADAPTERS = {"claude": ClaudeAdapter}


def state_path(surface):
    if not UUID.fullmatch(surface):
        raise Attention("This tab couldn’t be identified.")
    return ROOT / "operations" / (surface + ".json")


class Operation:
    def __init__(self, surface, state=None):
        self.path = state_path(surface)
        self.data = state or {"surfaceID": surface, "phase": "preparing", "activities": [],
                              "summary": "", "detail": "Checking the tab…"}

    def publish(self):
        self.data["updatedAt"] = time.time()
        write_json(self.path, self.data)
        print(json.dumps(self.data, ensure_ascii=False), flush=True)

    def phase(self, phase, detail):
        self.data.update(phase=phase, detail=detail)
        self.publish()

    def event(self, key, label, status="active", detail=""):
        activity = {"id": key, "label": label[:180], "status": status, "detail": detail[:500]}
        entries = self.data["activities"]
        for i, old in enumerate(entries):
            if old["id"] == key:
                entries[i] = activity
                break
        else:
            entries.append(activity)
        self.data["activities"] = entries[-150:]
        self.data["detail"] = label
        self.publish()


class ActivityReader:
    def __init__(self, request_id, protocol="marker-v1"):
        self.request_id = request_id
        self.protocol = protocol
        self.interrupted = False
        self.received = False
        self.ready = False
        self.blocked = False
        self.summary = ""
        self.tools = {}
        self.pending_skill_bodies = set()
        self.final_id = None
        self.turn_ended = False

    def consume(self, row, op):
        if row.get("isSidechain") or self.interrupted:
            return
        if row.get("type") == "system" and row.get("subtype") == "turn_duration" and self.final_id:
            self.turn_ended = True
            return
        message = row.get("message", {})
        content = message.get("content", [])
        if row.get("type") == "user":
            # Claude injects a Skill body as a user-role turn companion, tied
            # to the Skill call we observed. It is not a new request. Do not
            # exempt arbitrary isMeta rows (peer messages also use isMeta).
            skill_id = row.get("sourceToolUseID")
            if (self.received and self.final_id is None and row.get("isMeta") is True
                    and row.get("turnCompanion") is True and skill_id in self.pending_skill_bodies):
                self.pending_skill_bodies.remove(skill_id)
                return
            # A blocking Stop hook makes Claude continue the same turn: Claude Code
            # injects "Stop hook feedback:" as a meta user row right after the reply it
            # blocked. That is part of this wrap-up, not someone speaking. Wait for the
            # new final reply.
            if (self.received and self.final_id is not None and row.get("isMeta") is True
                    and isinstance(content, str) and content.startswith("Stop hook feedback:")):
                self.ready = self.blocked = self.turn_ended = False
                self.final_id = None
                return
            # Notes Claude Code adds by itself mid-wrap-up are nobody speaking, and must
            # not cancel a save. Observed shapes (Claude Code 2.1.330): isMeta,
            # no origin, and either not a turn companion (a system reminder), or a
            # companion with no Skill call behind it whose whole text is one bracketed
            # notice, like "[Earlier usage-limit notes no longer apply…]". Anything with
            # an origin (a peer, a channel), an uncorrelated Skill-style companion,
            # Stop-hook feedback, and any ordinary message still count as someone
            # speaking.
            if self.received and row.get("isMeta") is True and not row.get("origin"):
                text = content.strip() if isinstance(content, str) else None
                plain_note = not row.get("turnCompanion") and not (text or "").startswith("Stop hook feedback:")
                bracket_notice = (row.get("turnCompanion") is True and not row.get("sourceToolUseID")
                                  and text is not None and text.startswith("[") and text.endswith("]")
                                  and "\n" not in text)
                if plain_note or bracket_notice:
                    return
            is_tool_result = isinstance(content, list) and all(item.get("type") == "tool_result" for item in content)
            if not is_tool_result:
                # A plain completion phrase is valid only within the delivered
                # request's turn. Never let a later conversation authorize exit.
                if self.received and self.protocol == "plain-v1":
                    self.interrupted = True
                    self.ready = self.blocked = self.turn_ended = False
                    self.final_id = None
                    return
                self.ready = False
                self.turn_ended = False
                self.final_id = None
        if row.get("type") == "assistant" and message.get("stop_reason") != "end_turn":
            self.ready = False
            self.turn_ended = False
        if isinstance(content, str):
            if self.request_id in content and row.get("type") == "user":
                self.received = True
                op.event("delivery", "Wrap-up instruction sent", "success")
            return
        if not self.received:
            if self.request_id in json.dumps(content) and row.get("type") == "user":
                self.received = True
                op.event("delivery", "Wrap-up instruction sent", "success")
            else:
                return
        for item in content:
            if item.get("type") == "tool_use":
                self.ready = False
                self.turn_ended = False
                tool = item.get("name", "Tool")
                inp = item.get("input", {})
                label = inp.get("description") or {"Read": "Reading a file", "Edit": "Updating a file",
                    "Write": "Writing a file", "Bash": "Running a command"}.get(tool, "Using " + tool)
                ident = item.get("id", "")
                self.tools[ident] = label
                if tool == "Skill" and ident:
                    self.pending_skill_bodies.add(ident)
                op.event(ident, label)
            elif item.get("type") == "tool_result":
                ident = item.get("tool_use_id", "")
                if ident in self.tools:
                    op.event(ident, self.tools[ident], "attention" if item.get("is_error") else "success",
                             "Tool reported an error" if item.get("is_error") else "Tool returned successfully")
            elif item.get("type") == "text" and row.get("type") == "assistant":
                text = item.get("text", "")
                if message.get("stop_reason") == "end_turn":
                    self.summary = text
                    self.final_id = row.get("uuid")
                    self.turn_ended = False
                    if self.protocol == "plain-v1":
                        last_line = text.strip().splitlines()[-1] if text.strip() else ""
                        self.ready = last_line in ("Ready to close.", "Ready to pause.")
                        self.blocked = last_line in ("I need your help before saving.", "I need your help before pausing.")
                    else:  # Interrupted operations retain their original protocol.
                        self.ready = text.rstrip().endswith("INTERMISSION_PREPARED:" + self.request_id)
                        self.blocked = text.rstrip().endswith("INTERMISSION_BLOCKED:" + self.request_id)


def snapshot_transcript(identity, op, expected_size=None):
    source = Path(identity["transcript"])
    data = source.read_bytes()
    if expected_size is not None and len(data) != expected_size:
        raise Attention("The session carried on after its wrap-up, so it wasn’t closed.")
    # Preserve the exact provider transcript as well as the resume identity.
    # A restart may take several attempts (the conversation moved on between
    # its idle check and exit); each attempt keeps its own copy.
    attempt = op.data.get("restartAttempt")
    suffix = f"-{attempt}" if attempt else ""
    destination = ROOT / "checkpoints" / (identity["sessionID"] + "-" + op.data["requestID"] + suffix + ".jsonl")
    destination.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    if destination.exists():
        if destination.read_bytes() != data:
            raise Attention("The session carried on after its copy was saved. The copy was kept.")
    else:
        with destination.open("xb") as f:
            os.chmod(destination, 0o600)
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
    op.data["checkpoint"] = str(destination)
    op.data["transcriptHash"] = hashlib.sha256(data).hexdigest()
    op.data["transcriptSize"] = len(data)
    op.event("checkpoint", "Copy of the session saved", "success")


@contextmanager
def transition_lock(surface_id):
    """Serializes cancellation acceptance with the irreversible exit boundary."""
    path = state_path(surface_id).with_suffix(".control.lock")
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    with path.open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        yield


def request_cancel(surface_id, request_id):
    with transition_lock(surface_id):
        state = read_json(state_path(surface_id))
        if (state.get("requestID") != request_id or
                state.get("retryStage") not in ("wrapup", "identify", "checkpoint", "restart-wait") or
                state.get("phase") not in ("preparing", "attention", "ready", "review")):
            raise Attention("It’s too late to cancel, or this changed meanwhile. Open the tab to check.")
        write_json(state_path(surface_id).with_suffix(".cancel.json"), {"requestID": request_id})
    print(json.dumps({"cancelRequested": True}), flush=True)


def cancel_if_requested(op):
    path = op.path.with_suffix(".cancel.json")
    if not path.exists() or read_json(path).get("requestID") != op.data.get("requestID"):
        return False
    # Cancelling abandons automatic exit, not agent work already started.
    ClaudeAdapter.check(op.data["identity"])
    op.data["retryStage"] = None
    if op.data.get("restart"):
        op.phase("running", "Restart cancelled. The session kept running.")
    else:
        op.phase("running", "Save cancelled. Any wrap-up already started can finish.")
    return True


def confirmed_paused(data):
    # A successful exit remains valid if a later stale Stop retry failed after
    # the user reused the tab. An unfinished/uncertain exit is never promoted.
    return data.get("phase") == "paused" or (
        data.get("phase") == "attention" and data.get("retryStage") == "stop"
        and any(e.get("id") == "exit" and e.get("status") == "success"
                for e in data.get("activities", [])))


def prepare(surface_id, expected_session=None, terminal_id=None):
    try:
        settings = read_settings()
        if settings.get("version") != 1:
            raise Attention("Intermission’s settings are from another version and can’t be read.")
        previous = read_json(state_path(surface_id)) if state_path(surface_id).exists() else {}
        surface = ghostty_surface(terminal_id or previous.get("terminalID", surface_id))
        identity = ClaudeAdapter.identify(surface)
        if expected_session and identity["sessionID"] != expected_session:
            raise Attention("Another session is in this tab since you clicked Save. Nothing was changed.")
        if previous:
            previous_id = previous.get("identity", {}).get("sessionID")
            if previous_id and (previous_id != identity["sessionID"] or previous.get("identity", {}).get("provider") != identity["provider"]):
                raise Attention("Another session is already saved here. It was left as it is.")
            if previous.get("phase") != "running" and not (confirmed_paused(previous) and expected_session == previous_id):
                raise Attention("An earlier save of this session didn’t finish. Finish that one first.")
        prefs = settings.get("providers", {}).get(identity["provider"], {})
        instruction = prefs.get("instruction", "").strip() if prefs.get("enabled") else ""
        if prefs.get("enabled") and not instruction:
            raise Attention("Enter a wrap-up instruction in Settings, or turn wrap-up off.")
    except Exception as e:
        raise PreflightAttention(str(e)) from e
    op = Operation(surface_id)
    op.data.update(identity=identity, terminalID=identity["surface"]["id"], requestID=uuid.uuid4().hex, name=surface["name"],
                   nameOverride=surface.get("nameOverride") or None, retryStage="identify", instruction=instruction,
                   timeoutSeconds=max(60, min(7200, int(prefs.get("timeoutMinutes", 30)) * 60)))
    op.event("identity", "Session found", "success")
    continue_prepare(op)


def continue_prepare(op):
    identity = op.data["identity"]
    if cancel_if_requested(op):
        return
    ClaudeAdapter.check(identity, idle=True)
    op.event("idle", "Claude is ready", "success")
    if not op.data.get("instruction"):
        snapshot_transcript(identity, op)
        op.data["retryStage"] = "checkpoint"
        op.phase("ready", "Checking once more before closing…")
        finish(op.data["surfaceID"])
        return
    # Persist the starting offset and delivery intent BEFORE delivering. Retry
    # only observes this request; uncertain delivery is never blindly resent.
    op.data.update(requestOffset=Path(identity["transcript"]).stat().st_size,
                   retryStage="wrapup", completionProtocol="plain-v1")
    op.event("delivery", "Sending the wrap-up instruction…")
    if cancel_if_requested(op):
        return
    sender = ClaudeAdapter.deliver(identity, op.data["instruction"], op.data["requestID"],
                                   ROOT / (op.data["requestID"] + "-delivery.json"))
    try:
        monitor_wrapup(op, sender)
    finally:
        if sender.poll() is None:
            sender.terminate()  # Our sender only, never the user's agent.


def restart_timeout(provider):
    try:
        settings = read_settings()
        minutes = int(settings.get("providers", {}).get(provider, {}).get("timeoutMinutes", 30))
    except (Attention, ValueError, TypeError, AttributeError):
        minutes = 30
    return max(60, min(7200, minutes * 60))


def restart(surface_id, expected_session=None, terminal_id=None):
    """Exit and resume the same conversation in the same tab, without a wrap-up.

    For updates and new tools or settings. Waits for the
    conversation to be idle and never interrupts a turn; exit, checkpoint and
    resume are Pause's and Resume's own verified steps.
    """
    try:
        previous = read_json(state_path(surface_id)) if state_path(surface_id).exists() else {}
        surface = ghostty_surface(terminal_id or previous.get("terminalID", surface_id))
        identity = ClaudeAdapter.identify(surface)
        if expected_session and identity["sessionID"] != expected_session:
            raise Attention("Another session is in this tab since you clicked Restart. Nothing was changed.")
        if previous:
            previous_id = previous.get("identity", {}).get("sessionID")
            if previous_id and (previous_id != identity["sessionID"] or previous.get("identity", {}).get("provider") != identity["provider"]):
                raise Attention("Another session is already saved here. It was left as it is.")
            # A paused record whose conversation is running again is history, not a
            # pause under way.
            if previous.get("phase") != "running" and not confirmed_paused(previous):
                raise Attention("A save or restart of this tab didn’t finish. Finish that one first.")
    except Exception as e:
        raise PreflightAttention(str(e)) from e
    op = Operation(surface_id)
    op.data.update(identity=identity, terminalID=identity["surface"]["id"], requestID=uuid.uuid4().hex,
                   name=surface.get("name"), restart=True, retryStage="restart-wait", restartAttempt=0,
                   timeoutSeconds=restart_timeout(identity["provider"]), waitStartedAt=time.time())
    op.event("identity", "Session found", "success")
    continue_restart(op)


# A turn has ended when, reading back over the main conversation (no
# sidechains, no bookkeeping rows), Claude's end-of-turn markers come after an
# assistant reply that ended its turn, with nothing new after them. Slash-
# command echoes don't count as new work.
def _local_command(row):
    content = (row.get("message") or {}).get("content")
    return isinstance(content, str) and (content.startswith("<command-name>")
        or "<local-command-stdout>" in content or "<local-command-caveat>" in content)


def _interrupted(row):
    # Claude Code's own marker when a turn is stopped with Esc.
    content = (row.get("message") or {}).get("content")
    texts = [content] if isinstance(content, str) else [
        item.get("text", "") for item in content or [] if isinstance(item, dict) and item.get("type") == "text"]
    return any(text.startswith("[Request interrupted by user") for text in texts)


def turn_state(transcript, tail_bytes=512 * 1024):
    """How the conversation's last turn stands, from its transcript.

    "ended": a reply that ended its turn followed by Claude's end-of-turn
    marker (turn_duration / stop_hook_summary), or a turn the user stopped
    (Esc). "replied": a reply that ended its turn with no marker yet (Claude
    writes none for some setups). "working": anything else.
    """
    path = Path(transcript)
    with path.open("rb") as f:
        size = f.seek(0, os.SEEK_END)
        f.seek(max(0, size - tail_bytes))
        lines = f.read().split(b"\n")
    if size > tail_bytes:
        lines = lines[1:]  # the first line may be cut
    marker = False
    for line in reversed(lines):
        try:
            row = json.loads(line)
        except (ValueError, UnicodeDecodeError):
            continue
        if not isinstance(row, dict) or row.get("isSidechain") or row.get("type") not in ("user", "assistant", "system"):
            continue
        if row["type"] == "system":
            marker = marker or row.get("subtype") in ("turn_duration", "stop_hook_summary")
            continue
        if row["type"] == "user" and _local_command(row):
            continue
        if row["type"] == "user" and row.get("isCompactSummary"):
            # An automatic compaction's summary, not a turn: one can follow a finished
            # turn, and counting it would leave a restart waiting.
            continue
        if row["type"] == "user" and _interrupted(row):
            return "ended"
        if row["type"] == "assistant":
            if (row.get("message") or {}).get("stop_reason") != "end_turn":
                return "working"
            return "ended" if marker else "replied"
        return "working"  # a new message or a tool result: work is under way
    return "working"


def turn_ended(transcript, tail_bytes=512 * 1024):
    return turn_state(transcript, tail_bytes) == "ended"


SETTLE_SECONDS = 3
# A finished reply with no end-of-turn marker needs a longer quiet spell.
UNMARKED_SETTLE_SECONDS = 20
# How often a waiting restart looks again, and how often it checks that
# Claude has exited after the exit keys (over EXIT_WAIT_SECONDS).
RESTART_POLL_SECONDS = 0.5
EXIT_POLL_SECONDS = 0.25
EXIT_WAIT_SECONDS = 15
TRANSIENT_CHECKS = 3


def check_steadily(identity):
    """ClaudeAdapter.check, riding out a few transient failures (Claude's list
    or Ghostty briefly unreadable). A different conversation or process fails
    at once."""
    failures = 0
    while True:
        try:
            return ClaudeAdapter.check(identity)
        except IdentityChanged:
            raise
        except Attention:
            failures += 1
            if failures > TRANSIENT_CHECKS:
                raise
            time.sleep(2)


def before_restart_step(op):
    """Test hook: the moment a settled restart starts its final checks."""


def continue_restart(op):
    surface_id = op.data["surfaceID"]
    last_detail = None
    settled_since = settled_size = None
    while True:
        identity = op.data["identity"]
        if cancel_if_requested(op):
            return
        current = check_steadily(identity)
        transcript = Path(identity["transcript"])
        size = transcript.stat().st_size
        state = turn_state(transcript)
        status = current.get("status")
        now = time.monotonic()
        if status == "idle" and state in ("ended", "replied"):
            # The same evidence Pause relies on (the turn ended), plus idle
            # readings far enough apart with nothing written: SETTLE_SECONDS
            # with Claude's end-of-turn marker, longer without one.
            needed = SETTLE_SECONDS if state == "ended" else UNMARKED_SETTLE_SECONDS
            if settled_since is None or size != settled_size:
                settled_since, settled_size = now, size
            elif now - settled_since >= needed:
                # Every tab restarts on its own as soon as it is idle, in parallel with
                # the others. Recheck right before the step: still idle, still finished,
                # unchanged.
                before_restart_step(op)
                current = check_steadily(identity)
                if (current.get("status") != "idle" or transcript.stat().st_size != settled_size
                        or turn_state(transcript) == "working"):
                    settled_since = settled_size = None
                    continue
                op.data["restartAttempt"] = op.data.get("restartAttempt", 0) + 1
                snapshot_transcript(identity, op, expected_size=settled_size)
                op.data["retryStage"] = "checkpoint"
                op.phase("ready", "Restarting…")
                finish(surface_id)
                op = Operation(surface_id, read_json(state_path(surface_id)))
                if op.data.get("retryStage") == "restart-wait" and op.data["phase"] == "preparing":
                    settled_since = settled_size = last_detail = None
                    continue
                if confirmed_paused(op.data):
                    resume(surface_id)
                return
        else:
            settled_since = settled_size = None
        if time.time() - op.data.get("waitStartedAt", time.time()) > op.data.get("timeoutSeconds", 1800):
            # The conversation is fine and still running; say why it wasn't
            # restarted, once, in its row. Other tabs carry on regardless.
            minutes = int(op.data.get("timeoutSeconds", 1800) // 60)
            op.data["retryStage"] = None
            if status == "idle" and state == "working":
                op.data["notice"] = (f"Not restarted: after {minutes} minutes Claude was idle, but its last turn "
                                     "never looked finished, so nothing was stopped.")
            else:
                op.data["notice"] = (f"Not restarted: Claude was still working after {minutes} minutes. "
                                     "Nothing was stopped.")
            op.phase("running", "Running")
            return
        detail = restart_wait_detail(status, state != "working")
        if detail != last_detail:
            op.phase("preparing", detail)
            last_detail = detail
        time.sleep(RESTART_POLL_SECONDS)


def restart_wait_detail(status, ended):
    if status == "waiting":
        return "Waiting to restart: Claude needs your input."
    if status == "busy":
        # Claude reports busy after its reply while a background agent or
        # task is still pending; restarting then would end that work.
        return "Waiting for background work…" if ended else "Waiting for its reply…"
    return "Waiting to restart…"


def monitor_wrapup(op, sender=None):
    identity = op.data["identity"]
    path = Path(identity["transcript"])
    offset = op.data["requestOffset"]
    request_id = op.data["requestID"]
    reader = ActivityReader(request_id, op.data.get("completionProtocol", "marker-v1"))
    tail = b""
    started = time.monotonic()
    last_status = None
    op.phase("preparing", "Waiting for the wrap-up…")
    while time.monotonic() - started < op.data.get("timeoutSeconds", 1800):
        if cancel_if_requested(op):
            return
        current = ClaudeAdapter.check(identity)
        if path.stat().st_size < offset:
            raise Attention("The session’s history changed unexpectedly, so this stopped.")
        with path.open("rb") as f:
            f.seek(offset)
            chunk = f.read()
            offset += len(chunk)
        tail += chunk
        lines = tail.split(b"\n")
        tail = lines.pop()
        for line in lines:
            if line:
                row = json.loads(line)
                if row.get("sessionId") == identity["sessionID"]:
                    reader.consume(row, op)
        if reader.interrupted:
            # Someone spoke to the agent mid-wrap-up, so it isn't safe to exit.
            # Nothing is wrong: the session is simply running again, and Pause
            # can start over. Say why once, in its row.
            op.data["notice"] = "Not saved: the session continued after the save request."
            op.phase("running", "Running")
            return
        status = current.get("status")
        if status != last_status:
            if status == "waiting":
                op.phase("attention", current.get("waitingFor") or "Claude needs you. Open the tab to continue.")
            elif status == "busy":
                op.phase("preparing", "Claude is wrapping up…")
            last_status = status
        if reader.blocked and reader.turn_ended and status == "idle":
            op.data["summary"] = reader.summary.replace("INTERMISSION_BLOCKED:" + request_id, "").strip()
            op.phase("attention", "The wrap-up didn’t finish. " + op.data["summary"][:500])
            return
        if reader.ready and reader.turn_ended and status == "idle":
            if cancel_if_requested(op):
                return
            op.data["summary"] = reader.summary.replace("INTERMISSION_PREPARED:" + request_id, "").strip()
            op.event("prepared", "Claude says the wrap-up is done", "reported")
            snapshot_transcript(identity, op, expected_size=offset)
            op.data["retryStage"] = "checkpoint"
            op.phase("ready", "Checking once more before closing…")
            finish(op.data["surfaceID"])
            return
        if not reader.received and sender and sender.poll() not in (None, 0):
            raise Attention("The wrap-up instruction couldn’t be sent. Open the tab to check; it wasn’t sent again.")
        if not reader.received and time.monotonic() - started > 90:
            raise Attention("Claude didn’t confirm the wrap-up instruction. Open the tab to check; it wasn’t sent again.")
        time.sleep(1)
    raise Attention("The wrap-up is taking longer than you allow, so the session was left running. Try again to keep waiting.")


def ghostty_keys(surface, pid, keys):
    # Values originate in verified provider identity, never an interpolated prompt.
    commands = []
    for key, modifiers in keys:
        commands.append(f'''if pid of targetTerminal is not {int(pid)} then error "Something else is running in this tab now."
send key {json.dumps(key)} modifiers {json.dumps(modifiers)} to targetTerminal''')
    source = f'''with timeout of 8 seconds
tell application id "com.mitchellh.ghostty"
set targetTerminal to first terminal whose id is "{surface}"
{chr(10).join(commands)}
end tell
end timeout'''
    run(["/usr/bin/osascript", "-e", source])


def finish(surface_id):
    op = Operation(surface_id, read_json(state_path(surface_id)))
    if op.data["phase"] not in ("review", "ready"):
        raise Attention("The session isn’t ready to close.")
    identity = op.data["identity"]
    if cancel_if_requested(op):
        return

    def changed_since_checkpoint():
        if hashlib.sha256(Path(identity["transcript"]).read_bytes()).hexdigest() == op.data["transcriptHash"]:
            return False
        if op.data.get("restart"):
            # Something reached the conversation after its idle check (a
            # message, a background task). Never exit over it: wait again.
            op.data["retryStage"] = "restart-wait"
            op.phase("preparing", "Waiting to restart…")
        else:
            op.phase("attention", "The session carried on after its wrap-up. Open the tab to check it.")
        return True

    if changed_since_checkpoint():
        return
    original_shell = process(identity["shellPID"])
    if (original_shell["pid"] != identity["shellPID"]
            or Path(original_shell["command"].lstrip("-")).name not in ("zsh", "bash", "fish")
            or original_shell["tty"] != identity["surface"].get("tty", original_shell["tty"])):
        raise Attention("This tab’s shell changed, so the session wasn’t closed.")
    op.data["exitShell"] = original_shell
    # The last checks run as close to the exit key as they can: Claude's own
    # state, then (under the transition lock, just before the key) the
    # transcript against its checkpoint.
    current = ClaudeAdapter.check(identity)
    if current.get("status") != "idle":
        if op.data.get("restart"):
            # A turn started after the idle check: never interrupt it.
            op.data["retryStage"] = "restart-wait"
            op.phase("preparing", "Waiting to restart…")
            return
        raise Attention("Claude is still working or waiting for you. Open the tab to continue.")
    with transition_lock(surface_id):
        if cancel_if_requested(op):
            return
        if changed_since_checkpoint():  # again, just before the key
            return
        op.data["retryStage"] = "stop"
        op.phase("stopping", "Restarting…" if op.data.get("restart") else "Closing the session…")
    # Normal exit only. Never paste /exit into potentially existing draft text.
    try:
        ghostty_keys(identity["surface"]["id"], identity["pid"], [("d", "control"), ("d", "control")])
    except Attention:
        pass  # One-press exit on older versions is allowed; inspect the outcome.
    exit_polls = int(EXIT_WAIT_SECONDS / EXIT_POLL_SECONDS) if op.data.get("restart") else 15
    for _ in range(exit_polls):
        try:
            old = process(identity["pid"])
            alive = old["start"] == identity["processStart"]
        except Attention:
            alive = False
        if not alive:
            surface = ghostty_surface(identity["surface"]["id"])
            shell = process(surface["pid"])
            if any(shell.get(key) != original_shell.get(key) for key in ("pid", "start", "tty", "command")) or shell["tty"] != surface["tty"] or Path(shell["command"].lstrip("-")).name not in ("zsh", "bash", "fish"):
                op.phase("attention", "Claude closed, but this tab couldn’t be checked. Open it to check.")
                return
            op.data["shell"] = shell
            op.event("exit", "Session closed", "success")
            op.data["pausedAt"] = time.time()
            op.phase("paused", "Saved")
            return
        time.sleep(EXIT_POLL_SECONDS if op.data.get("restart") else 1)
    op.phase("attention", "Claude didn’t close, and it wasn’t forced to. Open the tab to continue.")


def resume(surface_id):
    op = Operation(surface_id, read_json(state_path(surface_id)))
    session_id = op.data["identity"]["sessionID"]
    if not UUID.fullmatch(session_id):
        raise Attention("This saved session can’t be read.")
    lock_path = ROOT / "conversation-locks" / (session_id + ".lock")
    lock_path.parent.mkdir(parents=True, exist_ok=True)
    with lock_path.open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise Attention("This session is already being restored.")
        terminal_id = current_surface_id(op)
        if not UUID.fullmatch(terminal_id):
            raise Attention("The saved tab can’t be read.")
        terminal_lock = ROOT / "conversation-locks" / ("terminal-" + terminal_id + ".lock")
        with terminal_lock.open("a") as target_lock:
            try:
                fcntl.flock(target_lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                raise Attention("Another session is being restored in this tab. Try again when it finishes.")
            resume_operation(op)


def resume_operation(op):
    if not confirmed_paused(op.data):
        raise Attention("This session wasn’t fully saved, so it can’t be restored from here.")
    op.data["retryStage"] = "resume"
    op.phase("resuming", "Checking the tab…")
    identity = op.data["identity"]
    if not Path(identity["transcript"]).is_file():
        raise Attention("This session’s history is missing, so it can’t be restored. Intermission’s copy was kept.")
    checkpoint = Path(op.data.get("checkpoint", ""))
    if not checkpoint.is_file() or hashlib.sha256(checkpoint.read_bytes()).hexdigest() != op.data.get("transcriptHash"):
        raise Attention("Intermission’s copy of this session couldn’t be checked, so nothing was restored.")
    sessions = json.loads(run([identity["executable"], "agents", "--json"]))
    if any(r.get("sessionId") == identity["sessionID"] for r in sessions):
        raise Attention("This session is already running.")
    target_id = current_surface_id(op)
    surface = ghostty_surface(target_id, missing_ok=True)
    expected = op.data.get("shell")
    reusable = False
    if surface is not None and expected:
        foreground = process(surface["pid"])
        reusable = (all(foreground.get(k) == expected.get(k) for k in ("pid", "start", "tty", "command"))
                    and foreground["tty"] == surface["tty"]
                    and Path(foreground["command"].lstrip("-")).name in ("zsh", "bash", "fish"))
    if not reusable:
        if op.data.get("tabCreationAttempted"):
            raise Attention("A new tab may already have opened for this. Check Ghostty; another wasn’t opened.")
        if not Path(identity["cwd"]).is_dir():
            raise Attention("This session’s folder is missing, so no tab was opened.")
        op.data["tabCreationAttempted"] = True
        op.phase("resuming", "Opening a new tab for the saved session…")
        target_id = create_resume_terminal(identity, op.data.get("nameOverride"))
        op.data["terminalID"] = target_id
        op.data.pop("shell", None)
        op.publish()
        try:
            position = resume_tab_position(target_id)
        except Attention:
            position = "unknown"
        op.data["tabPosition"] = position
        op.event("tab-position", "New tab opened", "success",
                 "Opened at the end" if position == "last" else "Tab position changed or could not be confirmed; restoring into the new tab")
        for _ in range(30):
            surface = ghostty_surface(target_id)
            try:
                shell = process(surface["pid"])
                if shell["tty"] == surface["tty"] and Path(shell["command"].lstrip("-")).name in ("zsh", "bash", "fish"):
                    op.data["shell"] = shell
                    op.publish()
                    break
            except Attention:
                pass
            time.sleep(.2)
        else:
            raise Attention("The new tab didn’t get to its prompt, so nothing was restored.")
    expected = op.data.get("shell")
    if not expected:
        raise Attention("The new tab couldn’t be checked, so nothing was restored. Check Ghostty.")
    shell = process(surface["pid"])
    if (any(shell.get(key) != expected.get(key) for key in ("pid", "start", "tty", "command"))
            or shell["tty"] != surface["tty"]
            or Path(shell["command"].lstrip("-")).name not in ("zsh", "bash", "fish")):
        raise Attention("Something else is in this tab now, so nothing was restored.")
    op.event("resume-check", "Ready to restore", "success")
    sessions = json.loads(run([identity["executable"], "agents", "--json"]))
    if any(r.get("sessionId") == identity["sessionID"] for r in sessions):
        raise Attention("This session was opened somewhere else meanwhile.")
    op.phase("resuming", "Opening the session…")
    command = "cd -- " + shlex.quote(identity["cwd"]) + " && " + shlex.quote(identity["executable"]) + " --resume " + shlex.quote(identity["sessionID"])
    # Ctrl+C keeps a retained shell draft from combining with the resume command.
    source = f'''on run argv
with timeout of 8 seconds
tell application id "com.mitchellh.ghostty"
set targetTerminal to first terminal whose id is "{target_id}"
if pid of targetTerminal is not {shell['pid']} then error "Something else is running in this tab now."
send key "c" modifiers "control" to targetTerminal
delay 0.15
if pid of targetTerminal is not {shell['pid']} then error "Something else is running in this tab now."
input text (item 1 of argv) to targetTerminal
if pid of targetTerminal is not {shell['pid']} then error "Something else is running in this tab now."
send key "enter" to targetTerminal
end tell
end timeout
end run'''
    op.data["resumeSent"] = True
    op.publish()  # An uncertain send must never be repeated automatically.
    run(["/usr/bin/osascript", "-e", source, command])
    op.event("resume-start", "Waiting for Claude to open…")
    for _ in range(45):
        try:
            current = ClaudeAdapter.identify(ghostty_surface(target_id))
            if current["sessionID"] != identity["sessionID"]:
                raise IdentityChanged("A different session opened in this tab. Nothing more was typed.")
            op.data["identity"] = current
            op.event("resume-start", "Session reopened", "success")
            op.event("resume", "Session restored", "success")
            op.phase("running", "Running")
            return
        except IdentityChanged:
            raise
        except Attention:
            pass
        time.sleep(1)
    op.phase("attention", "Couldn’t confirm the session opened. Check the tab; it wasn’t tried again.")



def retry(surface_id):
    op = Operation(surface_id, read_json(state_path(surface_id)))
    if op.data["phase"] not in ("attention", "preparing", "ready", "review", "stopping", "resuming"):
        raise Attention("There’s nothing to try again here.")
    stage = op.data.get("retryStage")
    if op.data["phase"] in ("ready", "review"):
        stage = "checkpoint"
    if stage == "restart-wait":
        # Wait afresh; nothing has been sent to the conversation yet. Try
        # Again is one tab on its own.
        op.data["waitStartedAt"] = time.time()
        continue_restart(op)
        return
    if stage == "identify":
        continue_prepare(op)
    elif stage == "wrapup":
        monitor_wrapup(op)  # Replays only this request. Never delivers again.
    elif stage == "checkpoint":
        op.phase("ready", "Checking once more before closing…")
        finish(surface_id)
    elif stage == "stop":
        # Exit may already have happened. Reconcile before sending any keys.
        identity = op.data["identity"]
        surface = ghostty_surface(current_surface_id(op))
        proc = process(surface["pid"])
        if op.data.get("exitShell") and all(proc.get(key) == op.data["exitShell"].get(key) for key in ("pid", "start", "tty", "command")) and proc["tty"] == surface["tty"] and Path(proc["command"].lstrip("-")).name in ("zsh", "bash", "fish"):
            op.data["shell"] = proc
            # Reconciliation proves the exit, not when it happened. Preserve
            # an existing pause time; do not invent one for an older record.
            op.phase("paused", "Saved")
        else:
            ClaudeAdapter.check(identity, idle=True)
            op.phase("ready", "Checking once more before closing…")
            finish(surface_id)
    elif stage == "resume":
        # A verified matching conversation is success even if the original
        # helper missed it. If input was attempted, never send it a second time.
        surface = ghostty_surface(current_surface_id(op), missing_ok=True)
        try:
            current = ClaudeAdapter.identify(surface) if surface is not None else None
        except Attention:
            current = None
        if current and current["sessionID"] == op.data["identity"]["sessionID"]:
            op.data["identity"] = current
            op.phase("running", "Running")
        elif op.data.get("resumeSent"):
            raise Attention("Couldn’t confirm the session opened. Open the tab to check; it wasn’t tried again.")
        else:
            op.phase("paused", "Checking the tab…")
            resume(surface_id)
    else:
        raise Attention("This older save can’t be tried again. Open the tab to check; the saved session is kept.")
    if stage in ("checkpoint", "stop"):
        # A restart carries on to its resume once the exit is confirmed; a
        # restart that went back to waiting carries on waiting.
        after = read_json(state_path(surface_id))
        if after.get("restart"):
            if after.get("retryStage") == "restart-wait" and after.get("phase") == "preparing":
                continue_restart(Operation(surface_id, after))
            elif confirmed_paused(after):
                resume(surface_id)


def dismiss(surface_id, confirmed=False):
    path = state_path(surface_id)
    if path.exists():
        state = read_json(path)
        if state.get("phase") not in ("attention", "paused", "running", "review"):
            raise Attention("This is still under way.")
        if not confirmed and state.get("phase") in ("paused", "attention", "review"):
            raise Attention("Deleting a saved session needs your confirmation. It was kept.")
        destination = ROOT / "history" / (surface_id + "-" + uuid.uuid4().hex + ".json")
        destination.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        os.replace(path, destination)
    print(json.dumps({"surfaceID": surface_id, "phase": "cleared", "activities": [], "summary": "", "detail": "Status cleared; the session was not changed."}), flush=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("action", choices=["inspect", "prepare", "restart", "finish", "resume", "retry", "cancel", "dismiss"])
    parser.add_argument("surface")
    parser.add_argument("--confirm-discard", action="store_true")
    parser.add_argument("--request-id")
    parser.add_argument("--expected-session")
    parser.add_argument("--terminal")
    args = parser.parse_args()
    ROOT.mkdir(parents=True, exist_ok=True, mode=0o700)
    try:
        if args.action == "inspect":
            identity = ClaudeAdapter.identify(ghostty_surface(args.surface))
            read_settings()
            print(json.dumps({"identity": identity, "enabled": True}))
            return
        if args.action == "cancel":
            request_cancel(args.surface, args.request_id)
            return
        path = state_path(args.surface)
        path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        with path.with_suffix(".lock").open("a") as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                print(json.dumps({"error": "An operation is already running for this terminal."}), flush=True)
                return
            try:
                if args.action == "dismiss":
                    dismiss(args.surface, confirmed=args.confirm_discard)
                elif args.action == "prepare":
                    prepare(args.surface, expected_session=args.expected_session, terminal_id=args.terminal)
                elif args.action == "restart":
                    restart(args.surface, expected_session=args.expected_session, terminal_id=args.terminal)
                else:
                    {"finish": finish, "resume": resume, "retry": retry}[args.action](args.surface)
            except Exception as e:
                if args.action == "dismiss":
                    raise
                previous = read_json(path) if path.exists() else None
                if isinstance(e, PreflightAttention):
                    print(json.dumps({"error": str(e), "preflight": True, "previous": previous}), flush=True)
                    sys.exit(1)
                op = Operation(args.surface, previous)
                op.phase("attention", str(e))
                sys.exit(1)
    except Exception as e:
        if args.action in ("inspect", "dismiss", "cancel"):
            print(json.dumps({"error": str(e)}), flush=True)
            sys.exit(1)
        print(json.dumps({"error": str(e)}), flush=True)
        sys.exit(1)


if __name__ == "__main__":
    main()

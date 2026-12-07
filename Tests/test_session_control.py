import contextlib
import sys
import importlib.util
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch, Mock

spec = importlib.util.spec_from_file_location("control", Path(__file__).parents[1] / "scripts/session_control.py")
control = importlib.util.module_from_spec(spec)
spec.loader.exec_module(control)

SURFACE = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
SESSION = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"


class PauseTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        patcher = patch.object(control, "ROOT", self.root)
        patcher.start()
        self.addCleanup(patcher.stop)
        self.stdout = patch("sys.stdout", new_callable=io.StringIO)
        self.stdout.start()
        self.addCleanup(self.stdout.stop)
        self.transcript = self.root / "conversation.jsonl"
        self.transcript.write_text(json.dumps({"sessionId": SESSION, "type": "user", "message": {"content": "marker phrase"}}) + "\n")
        self.identity = {"provider": "claude", "sessionID": SESSION, "pid": 100, "processStart": "start",
                         "cwd": "/work", "transcript": str(self.transcript), "status": "idle",
                         "shellPID": 90, "surface": {"id": SURFACE}, "executable": "/claude"}
        control.write_json(self.root / "settings.json", {"version": 1, "enabledSessions": [SESSION], "providers": {}})

    def operation(self, phase="review"):
        op = control.Operation(SURFACE)
        op.data.update(identity=self.identity, requestID="request", phase=phase)
        control.snapshot_transcript(self.identity, op)
        op.publish()
        return op

    def test_pid_start_reuse_is_rejected(self):
        live = [{"pid": 100, "sessionId": SESSION, "kind": "interactive", "startedAt": 1794793984296}]
        with patch.object(control, "process", return_value={"pid": 100, "tty": "/dev/ttys1", "start": "Mon Nov 16 01:53:03 2026", "command": "claude"}), \
             patch.object(control, "executable", return_value="/claude"), \
             patch.object(control, "run", return_value=json.dumps(live)), \
             patch.object(control, "read_json", return_value={"pid": 100, "procStart": "old"}):
            with self.assertRaises(control.Attention):
                control.ClaudeAdapter.identify({"pid": 100, "tty": "/dev/ttys1"})

    def test_supported_cli_identifies_without_optional_peer_metadata(self):
        transcript = self.root / "projects" / "agents" / (SESSION + ".jsonl")
        transcript.parent.mkdir(parents=True)
        transcript.write_text("{}\n")
        live = [{"pid": 100, "sessionId": SESSION, "kind": "interactive", "startedAt": 1794793984296,
                 "cwd": "/work", "status": "idle"}]
        proc = {"pid": 100, "parent": 90, "tty": "/dev/ttys1", "start": "Mon Nov 16 01:53:03 2026", "command": "claude"}
        with patch.object(control, "CLAUDE_ROOT", self.root), \
             patch.object(control, "process", return_value=proc), \
             patch.object(control, "executable", return_value="/claude"), \
             patch.object(control, "run", return_value=json.dumps(live)):
            identity = control.ClaudeAdapter.identify({"pid": 100, "tty": "/dev/ttys1"})
        self.assertEqual(identity["sessionID"], SESSION)
        self.assertIsNone(identity["socket"])

    def test_claude_started_by_a_script_that_waited_first_is_identified(self):
        # A script that waits 28 s and then execs claude leaves the process older than
        # the session. Pause must accept it.
        transcript = self.root / "projects" / "agents" / (SESSION + ".jsonl")
        transcript.parent.mkdir(parents=True)
        transcript.write_text("{}\n")
        start = "Mon Nov 16 01:53:03 2026"
        epoch = 1794793983
        proc = {"pid": 100, "parent": 90, "tty": "/dev/ttys1", "start": start, "command": "claude"}
        meta = {"pid": 100, "sessionId": SESSION, "procStart": start, "entrypoint": "cli", "pidDomain": "darwin"}

        def identify(after, record):
            live = [{"pid": 100, "sessionId": SESSION, "kind": "interactive", "startedAt": (epoch + after) * 1000,
                     "cwd": "/work", "status": "idle"}]
            record_path = self.root / "sessions" / "100.json"
            record_path.parent.mkdir(exist_ok=True)
            record_path.unlink(missing_ok=True)
            if record:
                record_path.write_text(json.dumps(record))
            with patch.object(control, "CLAUDE_ROOT", self.root), \
                 patch.object(control, "process", return_value=proc), \
                 patch.object(control, "executable", return_value="/claude"), \
                 patch.object(control, "run", return_value=json.dumps(live)):
                return control.ClaudeAdapter.identify({"pid": 100, "tty": "/dev/ttys1"})

        self.assertEqual(identify(28, meta)["sessionID"], SESSION)
        self.assertEqual(identify(1, None)["sessionID"], SESSION)
        for after, record in [(28, None),                                              # nothing proves the process
                              (28, {**meta, "procStart": "Mon Nov 16 01:50:00 2026"}),  # a reused PID
                              (28, {**meta, "sessionId": "other"}),
                              (-5, meta)]:                                             # registered before it started
            with self.subTest(after=after, record=record), self.assertRaises(control.Attention):
                identify(after, record)

    def test_a_wrap_up_asked_for_in_the_old_words_still_finishes(self):
        # Intermission updated mid-save: the agent answers the request it got.
        for text, ready, blocked in (("Done.\nReady to close.", True, False), ("Done.\nReady to pause.", True, False),
                                     ("I need your help before saving.", False, True), ("I need your help before pausing.", False, True)):
            reader = control.ActivityReader("request", "plain-v1")
            reader.received = True
            reader.consume({"type": "assistant", "message": {"stop_reason": "end_turn", "content": [{"type": "text", "text": text}]}},
                           control.Operation(SURFACE))
            self.assertEqual((reader.ready, reader.blocked), (ready, blocked), text)

    def test_changed_conversation_never_gets_preparation(self):
        control.write_json(self.root / "settings.json", {"version": 1, "enabledSessions": [], "providers": {}})
        with patch.object(control, "ghostty_surface", return_value={}), \
             patch.object(control.ClaudeAdapter, "identify", return_value=self.identity), \
             patch.object(control.ClaudeAdapter, "deliver") as deliver:
            with self.assertRaises(control.Attention):
                control.prepare(SURFACE, expected_session="different-session")
            deliver.assert_not_called()

    def test_no_instruction_checkpoints_and_exits_without_confirmation(self):
        control.write_json(self.root / "settings.json", {"version": 1, "providers": {}})
        with patch.object(control, "ghostty_surface", return_value={"name": "test"}), \
             patch.object(control.ClaudeAdapter, "identify", return_value=self.identity), \
             patch.object(control.ClaudeAdapter, "check", return_value=self.identity), \
             patch.object(control.ClaudeAdapter, "deliver") as deliver, \
             patch.object(control, "finish") as finish:
            control.prepare(SURFACE)
            state = control.read_json(control.state_path(SURFACE))
            self.assertEqual(state["phase"], "ready")
            self.assertEqual(Path(state["checkpoint"]).read_bytes(), self.transcript.read_bytes())
            deliver.assert_not_called()
            finish.assert_called_once_with(SURFACE)

    def test_blank_enabled_instruction_rejected(self):
        control.write_json(self.root / "settings.json", {"version": 1, "enabledSessions": [SESSION], "providers": {"claude": {"enabled": True, "instruction": "  "}}})
        with patch.object(control, "ghostty_surface", return_value={}), \
             patch.object(control.ClaudeAdapter, "identify", return_value=self.identity):
            with self.assertRaises(control.Attention):
                control.prepare(SURFACE)

    def test_prepared_marker_is_correlated_and_only_a_report(self):
        op = control.Operation(SURFACE)
        reader = control.ActivityReader("request")
        def row(text, kind="assistant", stop="end_turn"):
            return {"type": kind, "message": {"stop_reason": stop, "content": [{"type": "text", "text": text}]}}
        reader.consume(row("INTERMISSION_PREPARED:request"), op)
        self.assertFalse(reader.ready)
        reader.consume({"type": "user", "message": {"content": "request"}}, op)
        reader.consume(row("INTERMISSION_PREPARED:other"), op)
        self.assertFalse(reader.ready)
        reader.consume(row("Done\nINTERMISSION_PREPARED:request"), op)
        self.assertTrue(reader.ready)
        self.assertNotEqual(op.data["phase"], "paused")
        reader.consume({"type": "user", "message": {"content": "new work"}}, op)
        self.assertFalse(reader.ready)
        self.assertFalse(reader.turn_ended)
        reader.consume({"type": "assistant", "message": {"content": [{"type": "tool_use", "id": "new", "name": "Bash", "input": {}}]}}, op)
        self.assertFalse(reader.ready)

    def test_new_delivery_uses_plain_reply_and_persists_protocol_before_send(self):
        op = control.Operation(SURFACE)
        op.data.update(identity={**self.identity, "socket": "/peer"}, requestID="request",
                       instruction="write your notes", retryStage="identify")
        sender = Mock()
        sender.poll.return_value = 0
        def spawn(*args, **kwargs):
            state = control.read_json(op.path)
            self.assertEqual(state["completionProtocol"], "plain-v1")
            self.assertEqual(state["retryStage"], "wrapup")
            return sender
        with patch.object(control.ClaudeAdapter, "check", return_value=self.identity), \
             patch.object(Path, "is_socket", return_value=True), \
             patch.object(control.subprocess, "Popen", side_effect=spawn), \
             patch.object(control, "monitor_wrapup"):
            control.continue_prepare(op)
        prompt = sender.stdin.write.call_args.args[0]
        self.assertIn("Ready to close.", prompt)
        self.assertIn("write your notes", prompt)
        self.assertNotIn("INTERMISSION_PREPARED", prompt)
        self.assertNotIn("INTERMISSION_BLOCKED", prompt)

    def test_plain_completion_requires_receipt_and_finished_turn(self):
        op = control.Operation(SURFACE)
        reader = control.ActivityReader("request", "plain-v1")
        final = {"type": "assistant", "uuid": "final", "message": {
            "stop_reason": "end_turn", "content": [{"type": "text", "text": "Saved.\nReady to close."}]}}
        reader.consume(final, op)
        self.assertFalse(reader.ready)
        reader.consume({"type": "user", "message": {"content": "request"}}, op)
        reader.consume({**final, "message": {**final["message"], "stop_reason": "tool_use"}}, op)
        self.assertFalse(reader.ready)
        reader.consume({"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": "tool"}]}}, op)
        self.assertFalse(reader.interrupted)
        reader.consume(final, op)
        self.assertTrue(reader.ready)
        self.assertFalse(reader.turn_ended)
        reader.consume({"type": "system", "subtype": "turn_duration"}, op)
        self.assertTrue(reader.turn_ended)

    def test_skill_body_is_a_correlated_turn_companion_not_new_work(self):
        # Shape observed in a real Claude transcript after Skill(save).
        op = control.Operation(SURFACE)
        reader = control.ActivityReader("request", "plain-v1")
        reader.consume({"type": "user", "message": {"content": "request"}}, op)
        reader.consume({"type": "assistant", "message": {"stop_reason": "tool_use", "content": [
            {"type": "tool_use", "id": "skill", "name": "Skill", "input": {"skill": "save"}}]}}, op)
        reader.consume({"type": "user", "message": {"content": [
            {"type": "tool_result", "tool_use_id": "skill", "content": "Launching skill: save"}]}}, op)
        body = {"type": "user", "isMeta": True, "turnCompanion": True, "sourceToolUseID": "skill",
                "message": {"content": [{"type": "text", "text": "Base directory for this skill: /skills/save"}]}}
        reader.consume(body, op)
        self.assertFalse(reader.interrupted)
        reader.consume({"type": "assistant", "uuid": "final", "message": {
            "stop_reason": "end_turn", "content": [{"type": "text", "text": "Ready to close."}]}}, op)
        reader.consume({"type": "system", "subtype": "turn_duration"}, op)
        self.assertTrue(reader.ready and reader.turn_ended)
        reader.consume(body, op)  # Cannot be reused to bless a later user turn.
        self.assertTrue(reader.interrupted)
        self.assertFalse(reader.ready)

    def test_stop_hook_feedback_continues_the_wrapup_turn(self):
        # A blocking Stop hook injected feedback after the reply; Claude then answered
        # again.
        op = control.Operation(SURFACE)
        reader = control.ActivityReader("request", "plain-v1")
        reader.consume({"type": "user", "message": {"content": "request"}}, op)
        final = {"type": "assistant", "uuid": "final", "message": {
            "stop_reason": "end_turn", "content": [{"type": "text", "text": "Saved.\nReady to close."}]}}
        reader.consume(final, op)
        self.assertTrue(reader.ready)
        reader.consume({"type": "user", "isMeta": True, "message": {
            "content": "Stop hook feedback:\nYour reply says you can't do something."}}, op)
        self.assertFalse(reader.interrupted)
        self.assertFalse(reader.ready)
        reader.consume({**final, "uuid": "final2"}, op)
        reader.consume({"type": "system", "subtype": "turn_duration"}, op)
        self.assertTrue(reader.ready and reader.turn_ended)
        # Before any reply exists, the same text is not a hook continuation.
        early = control.ActivityReader("request", "plain-v1")
        early.consume({"type": "user", "message": {"content": "request"}}, op)
        early.consume({"type": "user", "isMeta": True, "message": {"content": "Stop hook feedback: x"}}, op)
        self.assertTrue(early.interrupted)

    def test_unrelated_meta_messages_still_interrupt_plain_wrapup(self):
        peer = {"origin": {"kind": "peer", "from": "uds:/tmp/cc-socks/1.sock"}}
        for extra in (peer, {**peer, "turnCompanion": True, "sourceToolUseID": "unknown"},
                      {"turnCompanion": True, "sourceToolUseID": "unknown"}):
            with self.subTest(extra=extra):
                op = control.Operation(SURFACE)
                reader = control.ActivityReader("request", "plain-v1")
                reader.consume({"type": "user", "message": {"content": "request"}}, op)
                reader.consume({"type": "user", "isMeta": True, **extra,
                                "message": {"content": "A peer asks for new work"}}, op)
                self.assertTrue(reader.interrupted)

    def test_claude_codes_own_note_does_not_interrupt_wrapup(self):
        # Claude Code can add "[Earlier usage-limit notes no longer apply…]" (isMeta,
        # no origin) mid-wrap-up; it must not cancel the pause.
        op = control.Operation(SURFACE)
        reader = control.ActivityReader("request", "plain-v1")
        reader.consume({"type": "user", "message": {"content": "request"}}, op)
        # The exact live shape: a turn companion, no origin, no Skill call behind it.
        live = {"type": "user", "isMeta": True, "isSidechain": False, "turnCompanion": True, "message": {
            "role": "user", "content": "[Earlier usage-limit notes no longer apply. Continue working normally. Don't mention this to the user.]"}}
        reader.consume(live, op)
        self.assertFalse(reader.interrupted)
        reader.consume({"type": "user", "isMeta": True, "message": {"content": "<system-reminder>x</system-reminder>"}}, op)
        self.assertFalse(reader.interrupted)
        reader.consume({"type": "assistant", "uuid": "final", "message": {
            "stop_reason": "end_turn", "content": [{"type": "text", "text": "Saved.\nReady to close."}]}}, op)
        reader.consume({"type": "system", "subtype": "turn_duration"}, op)
        self.assertTrue(reader.ready and reader.turn_ended)
        reader.consume(live, op)  # after the final reply too
        self.assertFalse(reader.interrupted)
        self.assertTrue(reader.ready)
        # A companion that isn't one bracketed notice, or has an origin, still interrupts.
        for row in ({**live, "message": {"content": "Please also redo the menu."}},
                    {**live, "origin": {"kind": "channel"}},
                    {**live, "sourceToolUseID": "unknown"}):
            other = control.ActivityReader("request", "plain-v1")
            other.consume({"type": "user", "message": {"content": "request"}}, op)
            other.consume(row, op)
            self.assertTrue(other.interrupted, row)
        # A person's message still interrupts.
        person = control.ActivityReader("request", "plain-v1")
        person.consume({"type": "user", "message": {"content": "request"}}, op)
        person.consume({"type": "user", "message": {"content": "wait, one more thing"}}, op)
        self.assertTrue(person.interrupted)

    def test_plain_completion_does_not_accept_embedded_or_blocked_phrase(self):
        op = control.Operation(SURFACE)
        reader = control.ActivityReader("request", "plain-v1")
        reader.consume({"type": "user", "message": {"content": "request"}}, op)
        for text in ("Not Ready to close.", "Ready to close.\nStill working.",
                     "Ready to close.\nI need your help before saving."):
            reader.consume({"type": "assistant", "uuid": "final", "message": {
                "stop_reason": "end_turn", "content": [{"type": "text", "text": text}]}}, op)
            self.assertFalse(reader.ready)
        self.assertTrue(reader.blocked)

    def test_plain_wrapup_replay_and_interruption(self):
        for interrupted in (False, True):
            with self.subTest(interrupted=interrupted):
                rows = [{"type": "user", "message": {"content": "request"}}]
                if interrupted:
                    rows.append({"type": "user", "message": {"content": "new work"}})
                rows += [
                    {"type": "assistant", "uuid": "final", "message": {
                        "stop_reason": "end_turn", "content": [{"type": "text", "text": "Saved.\nReady to close."}]}},
                    {"type": "system", "subtype": "turn_duration"},
                ]
                self.transcript.write_text("".join(json.dumps({"sessionId": SESSION, **r}) + "\n" for r in rows))
                op = control.Operation(SURFACE)
                op.data.update(identity=self.identity, requestID="request", phase="attention",
                               retryStage="wrapup", requestOffset=0, completionProtocol="plain-v1")
                op.publish()
                with patch.object(control.ClaudeAdapter, "check", return_value=self.identity), \
                     patch.object(control.ClaudeAdapter, "deliver") as deliver, \
                     patch.object(control, "finish") as finish:
                    if interrupted:
                        # Not exited; back to Running with a note, so Pause can start over.
                        control.retry(SURFACE)
                        finish.assert_not_called()
                        saved = json.loads(control.state_path(SURFACE).read_text())
                        self.assertEqual(saved["phase"], "running")
                        self.assertIn("session continued", saved["notice"])
                    else:
                        control.retry(SURFACE)
                        finish.assert_called_once_with(SURFACE)
                    deliver.assert_not_called()

    def test_real_tool_activity_and_errors_are_distinct(self):
        op = control.Operation(SURFACE)
        reader = control.ActivityReader("request")
        reader.received = True
        reader.consume({"type": "assistant", "message": {"content": [{"type": "tool_use", "id": "tool", "name": "Bash", "input": {"description": "Run tests"}}]}}, op)
        self.assertEqual(op.data["activities"][-1]["status"], "active")
        reader.consume({"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": "tool", "is_error": True}]}}, op)
        self.assertEqual(op.data["activities"][-1]["status"], "attention")

    def test_changed_transcript_never_exits(self):
        self.operation()
        self.transcript.write_text(self.transcript.read_text() + "new work\n")
        with patch.object(control.ClaudeAdapter, "check", return_value=self.identity), patch.object(control, "ghostty_keys") as keys:
            control.finish(SURFACE)
            keys.assert_not_called()
        self.assertEqual(control.read_json(control.state_path(SURFACE))["phase"], "attention")

    def test_not_reviewed_never_exits(self):
        self.operation("preparing")
        with patch.object(control, "ghostty_keys") as keys:
            with self.assertRaises(control.Attention):
                control.finish(SURFACE)
            keys.assert_not_called()

    def test_exit_requires_verified_original_shell(self):
        self.operation()
        with patch.object(control.ClaudeAdapter, "check", return_value=self.identity), \
             patch.object(control, "ghostty_keys"), \
             patch.object(control, "process", side_effect=[{"pid": 90, "tty": "/dev/ttys1", "start": "original", "command": "zsh"}, control.Attention("gone"), {"pid": 999, "tty": "/dev/ttys1", "command": "zsh"}]), \
             patch.object(control, "ghostty_surface", return_value={"pid": 999, "tty": "/dev/ttys1"}):
            control.finish(SURFACE)
        self.assertEqual(control.read_json(control.state_path(SURFACE))["phase"], "attention")

    def test_confirmed_exit_then_exact_resume_and_second_pause(self):
        self.operation()
        shell = {"pid": 90, "parent": 1, "tty": "/dev/ttys1", "start": "shell start", "command": "-/bin/zsh"}
        surface = {"id": SURFACE, "pid": 90, "tty": "/dev/ttys1", "name": "test"}
        with patch.object(control.ClaudeAdapter, "check", return_value=self.identity), \
             patch.object(control, "ghostty_keys") as keys, \
             patch.object(control, "process", side_effect=[shell, control.Attention("gone"), shell]), \
             patch.object(control, "ghostty_surface", return_value=surface):
            control.finish(SURFACE)
            keys.assert_called_once()
        self.assertEqual(control.read_json(control.state_path(SURFACE))["phase"], "paused")
        with patch.object(control, "ghostty_surface", return_value=surface), \
             patch.object(control, "process", return_value=shell), \
             patch.object(control, "run", side_effect=["[]", "[]", ""]) as runner, \
             patch.object(control.ClaudeAdapter, "identify", return_value=self.identity):
            control.resume(SURFACE)
            self.assertIn(SESSION, runner.call_args_list[2].args[0][-1])
        self.assertEqual(control.read_json(control.state_path(SURFACE))["phase"], "running")
        with patch.object(control, "ghostty_surface", return_value=surface), \
             patch.object(control.ClaudeAdapter, "identify", return_value=self.identity), \
             patch.object(control.ClaudeAdapter, "check", return_value=self.identity), \
             patch.object(control, "finish") as finish:
            control.prepare(SURFACE)
            finish.assert_called_once_with(SURFACE)
        self.assertEqual(control.read_json(control.state_path(SURFACE))["phase"], "ready")
        self.assertEqual(len(list((self.root / "checkpoints").glob("*.jsonl"))), 2)

    def test_headless_claude_never_qualifies_even_with_matching_folder(self):
        with patch.object(control, "process", return_value={"pid": 100, "tty": "/dev/??", "command": "/claude"}), \
             patch.object(control, "run") as runner:
            with self.assertRaises(control.Attention):
                control.ClaudeAdapter.identify({"pid": 100, "tty": "/dev/??", "cwd": "/work"})
            runner.assert_not_called()

    def test_closed_tab_resume_preserves_operation_and_next_pause_targets_new_tab(self):
        op = self.operation("paused")
        op.data["identity"]["cwd"] = str(self.root)
        op.publish()
        new_id = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
        shell = {"pid": 91, "parent": 1, "tty": "/dev/ttys2", "start": "new shell", "command": "-/bin/zsh"}
        surface = {"id": new_id, "pid": 91, "tty": shell["tty"], "name": "test"}
        current = {**self.identity, "surface": surface, "shellPID": 91}
        def create(identity, name_override=None):
            self.assertTrue(control.read_json(op.path)["tabCreationAttempted"])
            # No title was set on the original tab: none is set on the new one.
            self.assertIsNone(name_override)
            return new_id
        def execute(args, **kwargs):
            if args[1:3] == ["agents", "--json"]:
                return "[]"
            self.assertTrue(control.read_json(op.path)["resumeSent"])
            self.assertIn(new_id, args[2])
            self.assertIn(SESSION, args[-1])
            return ""
        with patch.object(control, "ghostty_surface", side_effect=[None, surface, surface]), \
             patch.object(control, "create_resume_terminal", side_effect=create) as created, \
             patch.object(control, "resume_tab_position", return_value="last") as position, \
             patch.object(control, "process", return_value=shell), \
             patch.object(control, "run", side_effect=execute), \
             patch.object(control.ClaudeAdapter, "identify", return_value=current):
            control.resume(SURFACE)
            created.assert_called_once()
            position.assert_called_once_with(new_id)
        state = control.read_json(op.path)
        self.assertEqual(state["phase"], "running")
        self.assertEqual(state["surfaceID"], SURFACE)
        self.assertEqual(state["terminalID"], new_id)
        self.assertFalse(control.state_path(new_id).exists())
        with patch.object(control, "ghostty_surface", return_value=surface) as lookup, \
             patch.object(control.ClaudeAdapter, "identify", return_value=current), \
             patch.object(control, "continue_prepare"):
            control.prepare(SURFACE, expected_session=SESSION)
            lookup.assert_called_once_with(new_id)
        self.assertNotIn("tabCreationAttempted", control.read_json(op.path))

    def test_uncertain_tab_creation_is_not_repeated_on_retry(self):
        op = self.operation("paused")
        op.data["identity"]["cwd"] = str(self.root)
        op.publish()
        with patch.object(control, "ghostty_surface", return_value=None), \
             patch.object(control, "run", return_value="[]"), \
             patch.object(control, "create_resume_terminal", side_effect=control.Attention("delivery unknown")) as created:
            with self.assertRaisesRegex(control.Attention, "delivery unknown"):
                control.resume(SURFACE)
            with self.assertRaisesRegex(control.Attention, "may already have opened"):
                control.retry(SURFACE)
            created.assert_called_once()
        self.assertFalse(control.read_json(op.path).get("resumeSent", False))

    def test_new_tab_order_race_or_lookup_failure_does_not_block_verified_resume(self):
        for observed in ["not-last", control.Attention("Position lookup failed")]:
            with self.subTest(observed=str(observed)):
                op = self.operation("paused")
                op.data["identity"]["cwd"] = str(self.root)
                op.publish()
                new_id = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
                shell = {"pid": 91, "start": "new shell", "tty": "/dev/ttys2", "command": "zsh"}
                surface = {"id": new_id, "pid": 91, "tty": shell["tty"]}
                inputs = []
                def execute(args, **kwargs):
                    if args[1:3] == ["agents", "--json"]:
                        return "[]"
                    if args[1:3] == ["-l", "JavaScript"]:
                        self.assertEqual(args[-1], new_id)
                        self.assertEqual(control.read_json(op.path)["terminalID"], new_id)
                        if isinstance(observed, Exception):
                            raise observed
                        return observed
                    inputs.append(args)
                    return ""
                with patch.object(control, "ghostty_surface", side_effect=[None, surface, surface]), \
                     patch.object(control, "create_resume_terminal", return_value=new_id) as create, \
                     patch.object(control, "process", return_value=shell), \
                     patch.object(control, "run", side_effect=execute), \
                     patch.object(control.ClaudeAdapter, "identify", return_value={**self.identity, "surface": surface}):
                    control.resume(SURFACE)
                    create.assert_called_once()
                self.assertEqual(len(inputs), 1)
                self.assertIn(new_id, inputs[0][2])
                saved = control.read_json(op.path)
                self.assertEqual(saved["phase"], "running")
                self.assertEqual(saved["tabPosition"], "unknown" if isinstance(observed, Exception) else observed)

    def test_closed_tab_with_live_duplicate_never_creates_or_sends(self):
        self.operation("paused")
        with patch.object(control, "run", return_value=json.dumps([{"sessionId": SESSION}])), \
             patch.object(control, "create_resume_terminal") as created:
            with self.assertRaisesRegex(control.Attention, "already running"):
                control.resume(SURFACE)
            created.assert_not_called()

    def test_new_tab_foreground_change_prevents_resume_input(self):
        op = self.operation("paused")
        op.data["identity"]["cwd"] = str(self.root)
        op.publish()
        new_id = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
        surface = {"id": new_id, "pid": 91, "tty": "/dev/ttys2"}
        shell = {"pid": 91, "tty": surface["tty"], "start": "shell", "command": "zsh"}
        with patch.object(control, "ghostty_surface", side_effect=[None, surface]), \
             patch.object(control, "create_resume_terminal", return_value=new_id), \
             patch.object(control, "resume_tab_position", return_value="last"), \
             patch.object(control, "process", side_effect=[shell, {**shell, "command": "vim"}]), \
             patch.object(control, "run", return_value="[]") as runner:
            with self.assertRaisesRegex(control.Attention, "nothing was restored"):
                control.resume(SURFACE)
            self.assertEqual(runner.call_count, 1)
        self.assertNotIn("resumeSent", control.read_json(op.path))

    def test_two_resume_records_for_same_conversation_share_a_lock(self):
        op = self.operation("paused")
        lock_path = self.root / "conversation-locks" / (SESSION + ".lock")
        lock_path.parent.mkdir()
        with lock_path.open("a") as lock, patch.object(control, "resume_operation") as resume:
            control.fcntl.flock(lock, control.fcntl.LOCK_EX | control.fcntl.LOCK_NB)
            with self.assertRaisesRegex(control.Attention, "already being restored"):
                control.resume(SURFACE)
            resume.assert_not_called()

    def test_new_conversation_in_reused_tab_does_not_overwrite_old_save(self):
        old = self.operation("paused")
        before = old.path.read_bytes()
        new_id = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
        surface = {"id": SURFACE, "name": "Docs", "pid": 200}
        new_identity = {**self.identity, "sessionID": new_id, "surface": surface}
        with patch.object(control, "ghostty_surface", return_value=surface) as lookup, \
             patch.object(control.ClaudeAdapter, "identify", return_value=new_identity), \
             patch.object(control, "continue_prepare"):
            control.prepare(new_id, expected_session=new_id, terminal_id=SURFACE)
            lookup.assert_called_once_with(SURFACE)
            self.assertEqual(control.read_json(control.state_path(new_id))["terminalID"], SURFACE)
            self.assertEqual(old.path.read_bytes(), before)
            with self.assertRaisesRegex(control.Attention, "already saved here"):
                control.prepare(SURFACE, expected_session=new_id, terminal_id=SURFACE)
            self.assertEqual(old.path.read_bytes(), before)

    def test_manually_resumed_same_conversation_can_be_paused_again(self):
        op = self.operation("paused")
        target = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
        surface = {"id": target, "name": "Renamed"}
        identity = {**self.identity, "surface": surface}
        with patch.object(control, "ghostty_surface", return_value=surface), \
             patch.object(control.ClaudeAdapter, "identify", return_value=identity), \
             patch.object(control, "continue_prepare"):
            control.prepare(SURFACE, expected_session=SESSION, terminal_id=target)
        self.assertEqual(control.read_json(op.path)["terminalID"], target)
        self.assertTrue(Path(op.data["checkpoint"]).is_file())

    def test_legacy_completed_pause_resumes_in_new_tab_without_touching_occupant(self):
        op = self.operation("attention")
        old_shell = {"pid": 90, "start": "old", "tty": "/dev/ttys1", "command": "zsh"}
        op.data.update(retryStage="stop", shell=old_shell, activities=[{"id": "exit", "status": "success"}])
        op.data["identity"]["cwd"] = str(self.root)
        op.publish()
        new_id = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
        occupied = {"id": SURFACE, "pid": 400, "tty": "/dev/ttys1"}
        fresh = {"id": new_id, "pid": 91, "tty": "/dev/ttys2"}
        shell = {"pid": 91, "start": "fresh", "tty": fresh["tty"], "command": "zsh"}
        other = {"pid": 400, "start": "occupant", "tty": occupied["tty"], "command": "claude"}
        with patch.object(control, "ghostty_surface", side_effect=[occupied, fresh, fresh]), \
             patch.object(control, "process", side_effect=[other, shell, shell]), \
             patch.object(control, "create_resume_terminal", return_value=new_id) as create, \
             patch.object(control, "resume_tab_position", return_value="last"), \
             patch.object(control, "run", side_effect=["[]", "[]", ""]) as send, \
             patch.object(control.ClaudeAdapter, "identify", return_value={**self.identity, "surface": fresh}):
            control.resume(SURFACE)
            create.assert_called_once()
            command = send.call_args_list[-1].args[0]
            self.assertIn(new_id, command[2])
            self.assertNotIn(SURFACE, command[2])
        self.assertEqual(control.read_json(op.path)["phase"], "running")

    def test_unverified_exit_is_not_treated_as_a_saved_pause(self):
        op = self.operation("attention")
        op.data.update(retryStage="stop", activities=[])
        op.publish()
        with patch.object(control, "run") as send:
            with self.assertRaisesRegex(control.Attention, "wasn’t fully saved"):
                control.resume(SURFACE)
            send.assert_not_called()

    def test_bad_checkpoint_never_resumes_or_opens_a_tab(self):
        op = self.operation("paused")
        Path(op.data["checkpoint"]).write_text("corrupt")
        with patch.object(control, "run") as send, patch.object(control, "create_resume_terminal") as create:
            with self.assertRaisesRegex(control.Attention, "copy of this session couldn’t be checked"):
                control.resume(SURFACE)
            send.assert_not_called()
            create.assert_not_called()

    def test_saved_conversations_cannot_race_into_the_same_terminal(self):
        self.operation("paused")
        lock_path = self.root / "conversation-locks" / ("terminal-" + SURFACE + ".lock")
        lock_path.parent.mkdir()
        with lock_path.open("a") as lock, patch.object(control, "resume_operation") as resume:
            control.fcntl.flock(lock, control.fcntl.LOCK_EX | control.fcntl.LOCK_NB)
            with self.assertRaisesRegex(control.Attention, "Another session"):
                control.resume(SURFACE)
            resume.assert_not_called()

    def test_duplicate_live_copies_cannot_be_paused_by_one_record(self):
        live = [{"pid": p, "sessionId": SESSION, "kind": "interactive"} for p in [100, 200]]
        with patch.object(control, "process", return_value={"pid": 100, "tty": "/dev/ttys1", "command": "claude"}), \
             patch.object(control, "executable", return_value="/claude"), \
             patch.object(control, "run", return_value=json.dumps(live)):
            with self.assertRaisesRegex(control.Attention, "more than one tab"):
                control.ClaudeAdapter.identify({"pid": 100, "tty": "/dev/ttys1"})

    def test_clear_status_archives_without_touching_the_session(self):
        self.operation("attention")
        original = self.transcript.read_bytes()
        with patch.object(control, "run") as run, patch.object(control, "ghostty_keys") as keys:
            control.dismiss(SURFACE, confirmed=True)
            run.assert_not_called()
            keys.assert_not_called()
        self.assertFalse(control.state_path(SURFACE).exists())
        self.assertEqual(len(list((self.root / "history").glob("*.json"))), 1)
        self.assertEqual(self.transcript.read_bytes(), original)

    def test_active_operation_cannot_be_cleared(self):
        self.operation("preparing")
        with self.assertRaises(control.Attention):
            control.dismiss(SURFACE)
        self.assertTrue(control.state_path(SURFACE).exists())

    def test_saved_resume_point_requires_discard_confirmation(self):
        op = self.operation("paused")
        for phase in ["paused", "attention", "review"]:
            op.data["phase"] = phase
            op.data.pop("identity", None)
            op.publish()
            original = control.state_path(SURFACE).read_bytes()
            with self.assertRaises(control.Attention):
                control.dismiss(SURFACE)
            self.assertEqual(control.state_path(SURFACE).read_bytes(), original)
            result = control.subprocess.run([control.sys.executable, control.__file__, "dismiss", SURFACE],
                env={**control.os.environ, "INTERMISSION_DATA_DIR": str(self.root)}, capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("needs your confirmation", result.stdout)
            self.assertEqual(control.state_path(SURFACE).read_bytes(), original)

    def test_running_duplicate_is_not_resumed(self):
        op = self.operation("paused")
        shell = {"pid": 90, "tty": "/dev/ttys1"}
        op.data["shell"] = shell
        op.publish()
        with patch.object(control, "ghostty_surface", return_value={"pid": 90, "tty": "/dev/ttys1"}), \
             patch.object(control, "process", return_value=shell), \
             patch.object(control, "run", return_value=json.dumps([{"sessionId": SESSION}])) as runner:
            with self.assertRaises(control.Attention):
                control.resume(SURFACE)
            self.assertEqual(runner.call_count, 1)

    def test_main_preflight_failure_keeps_previous_record_unchanged(self):
        op = self.operation("running")
        op.data["retryStage"] = None
        op.publish()
        before = op.path.read_bytes()
        control.write_json(self.root / "settings.json", {"version": 1, "enabledSessions": [SESSION],
            "providers": {"claude": {"enabled": True, "instruction": " "}}})
        with patch.object(control.sys, "argv", [control.__file__, "prepare", SURFACE]), \
             patch.object(control, "ghostty_surface", return_value={}), \
             patch.object(control.ClaudeAdapter, "identify", return_value=self.identity), \
             patch.object(control.ClaudeAdapter, "deliver") as deliver, \
             patch.object(control, "ghostty_keys") as keys:
            with self.assertRaises(SystemExit) as exit_result:
                control.main()
            self.assertEqual(exit_result.exception.code, 1)
            deliver.assert_not_called()
            keys.assert_not_called()
        self.assertEqual(op.path.read_bytes(), before)
        error = json.loads(control.sys.stdout.getvalue().splitlines()[-1])
        self.assertTrue(error["preflight"])
        self.assertEqual(error["previous"]["phase"], "running")
        self.assertIn("instruction", error["error"])

    def test_two_surfaces_have_independent_cancellation(self):
        op = self.operation("preparing")
        op.data["retryStage"] = "wrapup"
        op.publish()
        other_id = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
        other = control.Operation(other_id)
        other.data.update(identity={**self.identity, "surface": {"id": other_id}}, requestID="other", retryStage="wrapup")
        other.publish()
        control.request_cancel(SURFACE, "request")
        with patch.object(control.ClaudeAdapter, "check", return_value=self.identity):
            self.assertFalse(control.cancel_if_requested(other))
            self.assertTrue(control.cancel_if_requested(op))
        self.assertEqual(control.read_json(other.path)["phase"], "preparing")

    def test_cli_rejects_competing_operation_without_changing_record(self):
        op = self.operation("preparing")
        before = op.path.read_bytes()
        with op.path.with_suffix(".lock").open("a") as lock:
            control.fcntl.flock(lock, control.fcntl.LOCK_EX)
            result = control.subprocess.run([control.sys.executable, control.__file__, "retry", SURFACE],
                env={**control.os.environ, "INTERMISSION_DATA_DIR": str(self.root)}, capture_output=True, text=True)
        self.assertIn("already running", result.stdout)
        self.assertEqual(op.path.read_bytes(), before)

    def test_cancel_is_request_scoped_and_prevents_exit(self):
        op = self.operation("ready")
        op.data["retryStage"] = "checkpoint"
        op.publish()
        with self.assertRaises(control.Attention):
            control.request_cancel(SURFACE, "stale-request")
        control.request_cancel(SURFACE, "request")
        with patch.object(control.ClaudeAdapter, "check", return_value=self.identity), \
             patch.object(control, "process", return_value={"pid": 90, "tty": "/dev/ttys1"}), \
             patch.object(control, "ghostty_keys") as keys:
            control.finish(SURFACE)
            keys.assert_not_called()
        state = control.read_json(control.state_path(SURFACE))
        self.assertEqual(state["phase"], "running")
        self.assertTrue(Path(state["checkpoint"]).exists())

    def test_cancel_after_stop_boundary_is_rejected(self):
        op = self.operation("stopping")
        op.data["retryStage"] = "stop"
        op.publish()
        before = op.path.read_bytes()
        with self.assertRaises(control.Attention):
            control.request_cancel(SURFACE, "request")
        self.assertEqual(op.path.read_bytes(), before)
        self.assertFalse(op.path.with_suffix(".cancel.json").exists())

    def test_cancel_does_not_claim_running_after_identity_change(self):
        op = self.operation("preparing")
        op.data["retryStage"] = "wrapup"
        op.publish()
        control.request_cancel(SURFACE, "request")
        with patch.object(control.ClaudeAdapter, "check", side_effect=control.Attention("changed")):
            with self.assertRaises(control.Attention):
                control.cancel_if_requested(op)
        self.assertEqual(control.read_json(op.path)["phase"], "preparing")

    def test_cancel_during_monitoring_does_not_deliver_or_exit(self):
        op = self.operation("preparing")
        op.data.update(retryStage="wrapup", requestOffset=0)
        op.publish()
        control.request_cancel(SURFACE, "request")
        with patch.object(control.ClaudeAdapter, "check", return_value=self.identity), \
             patch.object(control.ClaudeAdapter, "deliver") as deliver, \
             patch.object(control, "ghostty_keys") as keys:
            control.retry(SURFACE)
            deliver.assert_not_called()
            keys.assert_not_called()
        self.assertEqual(control.read_json(op.path)["phase"], "running")

    def test_retry_replays_completed_wrapup_without_redelivery(self):
        offset = self.transcript.stat().st_size
        rows = [
            {"type": "user", "message": {"content": "request"}},
            {"type": "assistant", "uuid": "final", "message": {"stop_reason": "end_turn", "content": [{"type": "text", "text": "Done\nINTERMISSION_PREPARED:request"}]}},
            {"type": "system", "subtype": "turn_duration"},
        ]
        with self.transcript.open("a") as f:
            for row in rows:
                f.write(json.dumps({"sessionId": SESSION, **row}) + "\n")
        op = control.Operation(SURFACE)
        op.data.update(identity=self.identity, requestID="request", phase="attention",
                       retryStage="wrapup", requestOffset=offset)
        op.publish()
        with patch.object(control.ClaudeAdapter, "check", return_value=self.identity), \
             patch.object(control.ClaudeAdapter, "deliver") as deliver, \
             patch.object(control, "finish") as finish:
            control.retry(SURFACE)
            deliver.assert_not_called()
            finish.assert_called_once_with(SURFACE)
        state = control.read_json(op.path)
        self.assertEqual(state["retryStage"], "checkpoint")
        self.assertEqual(state["summary"], "Done")
        self.assertEqual(Path(state["checkpoint"]).read_bytes(), self.transcript.read_bytes())

    def test_uncertain_delivery_retry_never_resends(self):
        op = self.operation("attention")
        op.data.update(retryStage="wrapup", requestOffset=self.transcript.stat().st_size)
        op.publish()
        with patch.object(control.ClaudeAdapter, "check", return_value=self.identity), \
             patch.object(control.ClaudeAdapter, "deliver") as deliver, \
             patch.object(control.time, "monotonic", side_effect=[0, 1, 91]), \
             patch.object(control.time, "sleep"):
            with self.assertRaisesRegex(control.Attention, "didn’t confirm the wrap-up"):
                control.retry(SURFACE)
            deliver.assert_not_called()

    def test_a_stale_cancel_never_claims_the_session_is_closing(self):
        control.write_json(control.state_path(SURFACE), {"requestID": "newer", "retryStage": "wrapup", "phase": "preparing"})
        with self.assertRaisesRegex(control.Attention, "or this changed meanwhile"):
            control.request_cancel(SURFACE, "older")

    def test_a_mac_with_no_settings_yet_uses_the_defaults(self):
        (control.ROOT / "settings.json").unlink(missing_ok=True)
        self.assertEqual(control.read_settings(), {"version": 1, "providers": {}})
        self.assertEqual(control.restart_timeout("claude"), 1800)
        (control.ROOT / "settings.json").write_text("{broken")
        with self.assertRaises(control.Attention):
            control.read_settings()

    def test_applescript_errors_read_as_their_message(self):
        failed = lambda text: Mock(returncode=1, stderr=text, stdout="")
        with patch.object(control.subprocess, "run", return_value=failed("41:97: execution error: Something else is running in this tab now. (-2700)\n")):
            with self.assertRaises(control.Attention) as caught:
                control.run(["/usr/bin/osascript"])
        self.assertEqual(str(caught.exception), "Something else is running in this tab now.")
        with patch.object(control.subprocess, "run", return_value=failed("plain trouble")):
            with self.assertRaises(control.Attention) as caught:
                control.run(["/bin/ps"])
        self.assertEqual(str(caught.exception), "plain trouble")

    def test_uncertain_resume_retry_only_checks_identity(self):
        op = self.operation("attention")
        op.data.update(retryStage="resume", resumeSent=True)
        op.publish()
        with patch.object(control, "ghostty_surface", return_value={}), \
             patch.object(control.ClaudeAdapter, "identify", side_effect=control.Attention("shell")), \
             patch.object(control, "run") as run:
            with self.assertRaisesRegex(control.Attention, "wasn’t tried again"):
                control.retry(SURFACE)
            run.assert_not_called()
        with patch.object(control, "ghostty_surface", return_value={}), \
             patch.object(control.ClaudeAdapter, "identify", return_value=self.identity), \
             patch.object(control, "run") as run:
            control.retry(SURFACE)
            run.assert_not_called()
        self.assertEqual(control.read_json(op.path)["phase"], "running")

    def test_stopped_retry_reconciles_original_shell_without_exit_keys(self):
        op = self.operation("attention")
        shell = {"pid": 90, "start": "original", "tty": "/dev/ttys1", "command": "zsh"}
        op.data.update(retryStage="stop", exitShell=shell)
        op.publish()
        with patch.object(control, "ghostty_surface", return_value={"pid": 90, "tty": "/dev/ttys1"}), \
             patch.object(control, "process", return_value=shell), \
             patch.object(control, "ghostty_keys") as keys:
            control.retry(SURFACE)
            keys.assert_not_called()
        self.assertEqual(control.read_json(op.path)["phase"], "paused")
        self.assertNotIn("pausedAt", control.read_json(op.path))
        op.data["phase"] = "attention"
        op.publish()
        with patch.object(control, "ghostty_surface", return_value={"pid": 90, "tty": "/dev/ttys1"}), \
             patch.object(control, "process", return_value={**shell, "start": "reused"}), \
             patch.object(control.ClaudeAdapter, "check", side_effect=control.Attention("changed")), \
             patch.object(control, "ghostty_keys") as keys:
            with self.assertRaises(control.Attention):
                control.retry(SURFACE)
            keys.assert_not_called()

    def test_checkpoint_retry_is_idempotent_but_never_overwrites(self):
        op = self.operation()
        checkpoint = Path(op.data["checkpoint"])
        original = checkpoint.read_bytes()
        control.snapshot_transcript(self.identity, op)
        self.transcript.write_text("new work")
        with self.assertRaises(control.Attention):
            control.snapshot_transcript(self.identity, op)
        self.assertEqual(checkpoint.read_bytes(), original)



    # Restart: exit and resume the same conversation in the same tab, no wrap-up. Never
    # interrupts a turn; reuses Pause's exit and Resume's send.
    def restart_fixtures(self):
        shell = {"pid": 90, "parent": 1, "tty": "/dev/ttys1", "start": "shell start", "command": "-/bin/zsh"}
        surface = {"id": SURFACE, "pid": 90, "tty": "/dev/ttys1", "name": "billing"}
        busy = {**self.identity, "status": "busy"}
        idle = {**self.identity, "status": "idle"}
        return shell, surface, busy, idle

    # A live-like conversation: the transcript is a real file and the check
    # path is real (ClaudeAdapter.check → identify, with its identity
    # comparison); only Claude's reported status, the clock and the terminal
    # are simulated.
    def live(self, script=None, status="busy", session=SESSION):
        test = self
        class Live:
            def __init__(self):
                self.t = 0.0
                self.status = status
                self.session = session
                self.failures = 0
                self.key_times = []
                self.script = sorted((script or {}).items())
            def sleep(self, seconds):
                self.t += seconds
                while self.script and self.script[0][0] <= self.t:
                    self.script.pop(0)[1](self)
            def identify(self, surface):
                if self.failures:
                    self.failures -= 1
                    raise control.Attention("Claude doesn’t list this session as running. Try again in a moment.")
                return {**test.identity, "sessionID": self.session, "status": self.status}
            def keys(self, *args):
                self.key_times.append(self.t)
        return Live()

    def rows(self, *rows):
        with self.transcript.open("a") as f:
            for row in rows:
                f.write(json.dumps({"sessionId": SESSION, **row}) + "\n")

    def mid_turn(self):
        self.rows({"type": "user", "message": {"content": "please do the thing"}},
                  {"type": "assistant", "message": {"stop_reason": "tool_use", "content": [{"type": "tool_use", "id": "t1", "name": "Bash", "input": {}}]}})

    def end_turn(self):
        # As Claude Code writes it: the reply, its end-of-turn markers, then bookkeeping.
        self.rows({"type": "assistant", "message": {"stop_reason": "end_turn", "content": [{"type": "text", "text": "Done."}]}},
                  {"type": "system", "subtype": "stop_hook_summary"},
                  {"type": "system", "subtype": "turn_duration"},
                  {"type": "cost-state"}, {"type": "last-prompt"})

    def details(self):
        out = []
        for line in sys.stdout.getvalue().splitlines():
            try:
                detail = json.loads(line).get("detail")
            except ValueError:
                continue
            if detail and (not out or out[-1] != detail):
                out.append(detail)
        return out

    def run_restart(self, live, process_effects=None, run_effects=None, extra=()):
        shell = {"pid": 90, "parent": 1, "tty": "/dev/ttys1", "start": "shell start", "command": "-/bin/zsh"}
        surface = {"id": SURFACE, "pid": 90, "tty": "/dev/ttys1", "name": "billing"}
        with contextlib.ExitStack() as stack:
            stack.enter_context(patch.object(control, "ghostty_surface", return_value=surface))
            stack.enter_context(patch.object(control.ClaudeAdapter, "identify", side_effect=live.identify))
            stack.enter_context(patch.object(control.time, "sleep", side_effect=live.sleep))
            stack.enter_context(patch.object(control.time, "monotonic", side_effect=lambda: live.t))
            stack.enter_context(patch.object(control, "ghostty_keys", side_effect=live.keys))
            new_tab = stack.enter_context(patch.object(control, "create_resume_terminal"))
            stack.enter_context(patch.object(control, "process",
                side_effect=process_effects or [shell, control.Attention("gone"), shell, shell, shell]))
            runner = stack.enter_context(patch.object(control, "run", side_effect=run_effects or ["[]", "[]", ""]))
            for item in extra:
                stack.enter_context(item)
            try:
                control.restart(SURFACE, expected_session=SESSION, terminal_id=SURFACE)
            finally:
                self.new_tab, self.runner = new_tab, runner
        return control.read_json(control.state_path(SURFACE))

    def test_restart_waits_for_the_reply_then_background_work_then_restarts_in_the_same_tab(self):
        self.mid_turn()
        def reply_ends(live): self.end_turn()          # status stays busy: a background agent is pending
        def background_done(live): live.status = "idle"
        live = self.live({5: reply_ends, 12: background_done})
        state = self.run_restart(live)
        self.assertEqual(len(live.key_times), 1)
        self.assertGreaterEqual(live.key_times[0], 12 + control.SETTLE_SECONDS)
        self.new_tab.assert_not_called()
        sent = self.runner.call_args_list[2].args[0]
        self.assertIn(SESSION, sent[-1])
        self.assertIn(SURFACE, sent[2])  # typed into the same terminal
        self.assertEqual(state["phase"], "running")
        self.assertEqual(state["terminalID"], SURFACE)
        details = self.details()
        self.assertLess(details.index("Waiting for its reply…"), details.index("Waiting for background work…"))
        self.assertLess(details.index("Waiting for background work…"), details.index("Restarting…"))
        # The checkpoint is the settled transcript, byte for byte.
        checkpoint = Path(state["checkpoint"])
        self.assertEqual(checkpoint.read_bytes(), self.transcript.read_bytes())

    def test_restart_waits_until_the_transcript_stops_changing(self):
        self.end_turn()
        def drift(live): self.rows({"type": "cost-state"})  # still ended, but written to
        live = self.live({1: drift, 2: drift, 3: drift}, status="idle")
        self.run_restart(live)
        self.assertEqual(len(live.key_times), 1)
        self.assertGreaterEqual(live.key_times[0], 3 + control.SETTLE_SECONDS)

    def test_idle_without_an_ended_turn_never_restarts(self):
        # Claude says idle, but the transcript's last word is a new message.
        self.end_turn()
        self.rows({"type": "user", "message": {"content": "a message that just arrived"}})
        control.write_json(self.root / "settings.json", {"version": 1, "providers": {"claude": {"timeoutMinutes": 1}}})
        live = self.live(status="idle")
        with patch.object(control.time, "time", side_effect=lambda: 1000 + live.t):
            state = self.run_restart(live)
        self.assertEqual(live.key_times, [])
        self.assertEqual(state["phase"], "running")
        self.assertIn("never looked finished", state["notice"])
        self.assertNotIn("still working", state["notice"])

    def test_a_turn_stopped_with_esc_counts_as_finished(self):
        self.mid_turn()
        self.rows({"type": "user", "message": {"content": [{"type": "text", "text": "[Request interrupted by user for tool use]"}]}})
        live = self.live(status="idle")
        state = self.run_restart(live)
        self.assertEqual(len(live.key_times), 1)
        self.assertLess(live.key_times[0], control.UNMARKED_SETTLE_SECONDS)
        self.assertEqual(state["phase"], "running")

    def test_a_finished_reply_without_claudes_marker_restarts_after_a_longer_quiet_spell(self):
        # Some setups never write turn_duration or stop_hook_summary.
        self.mid_turn()
        self.rows({"type": "assistant", "message": {"stop_reason": "end_turn", "content": [{"type": "text", "text": "Done."}]}},
                  {"type": "cost-state"})
        def written(live): self.rows({"type": "cost-state"})  # resets the quiet spell
        live = self.live({10: written}, status="idle")
        state = self.run_restart(live)
        self.assertEqual(len(live.key_times), 1)
        self.assertGreaterEqual(live.key_times[0], 10 + control.UNMARKED_SETTLE_SECONDS)
        self.assertEqual(state["phase"], "running")

    def step_hook(self, act):
        # Runs `act` the moment a settled restart starts its final checks.
        return patch.object(control, "before_restart_step", side_effect=lambda op: act())

    def test_the_recheck_inside_the_step_rides_out_transient_failures(self):
        self.end_turn()
        live = self.live(status="idle")
        def unreadable(): live.failures = 3
        state = self.run_restart(live, extra=[self.step_hook(unreadable)])
        self.assertEqual(len(live.key_times), 1)
        self.assertEqual(state["phase"], "running")

    def test_the_recheck_inside_the_step_stops_at_once_on_a_different_conversation(self):
        self.end_turn()
        live = self.live(status="idle")
        def replaced(): live.session = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
        with self.assertRaises(control.IdentityChanged):
            self.run_restart(live, extra=[self.step_hook(replaced)])
        self.assertEqual(live.key_times, [])
        self.assertFalse((self.root / "checkpoints").exists())

    def test_restart_never_exits_when_the_conversation_moved_on_after_its_checkpoint(self):
        self.end_turn()
        live = self.live(status="idle")
        original_finish = control.finish
        def finish_after_new_message(surface_id):
            # A message lands between the checkpoint and the exit key.
            self.rows({"type": "user", "message": {"content": "one more thing"}})
            control.finish = original_finish
            result = original_finish(surface_id)
            self.end_turn()
            return result
        state = self.run_restart(live, extra=[patch.object(control, "finish", side_effect=finish_after_new_message)])
        self.assertEqual(len(live.key_times), 1)
        self.assertEqual(state["phase"], "running")
        self.assertEqual(len(list((self.root / "checkpoints").glob("*.jsonl"))), 2)
        self.assertIn("Waiting to restart…", self.details())

    def test_restart_refuses_at_once_when_the_conversation_changes_while_waiting(self):
        self.mid_turn()
        def replaced(live): live.session = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
        live = self.live({4: replaced})
        with self.assertRaises(control.IdentityChanged):
            self.run_restart(live)
        self.assertEqual(live.key_times, [])
        self.runner.assert_not_called()
        self.assertFalse((self.root / "checkpoints").exists())

    def test_restart_rides_out_three_unreadable_checks_but_not_four(self):
        self.end_turn()
        def unreadable(count):
            def fail(live): live.failures = count
            return fail
        live = self.live({1: unreadable(3)}, status="idle")
        self.assertEqual(self.run_restart(live)["phase"], "running")
        control.state_path(SURFACE).unlink()
        self.transcript.write_text("")
        self.end_turn()
        live = self.live({1: unreadable(4)}, status="idle")
        with self.assertRaises(control.Attention):
            self.run_restart(live)
        self.assertEqual(live.key_times, [])

    def test_a_settled_tab_restarts_at_once_waiting_for_no_other(self):
        self.end_turn()
        live = self.live(status="idle")
        self.run_restart(live)
        self.assertLess(live.key_times[0], control.SETTLE_SECONDS + 2)

    def test_restart_exit_is_seen_in_quarter_seconds_over_the_same_fifteen(self):
        self.assertEqual(control.EXIT_WAIT_SECONDS / control.EXIT_POLL_SECONDS, 60)
        self.end_turn()
        live = self.live(status="idle")
        shell = {"pid": 90, "parent": 1, "tty": "/dev/ttys1", "start": "shell start", "command": "-/bin/zsh"}
        alive = {"pid": 100, "start": self.identity["processStart"]}
        # Claude takes one more look to exit, then is gone.
        state = self.run_restart(live, process_effects=[shell, alive, control.Attention("gone"), shell, shell, shell])
        self.assertEqual(state["phase"], "running")
        sleeps_after_keys = live.t - live.key_times[0]
        self.assertLess(sleeps_after_keys, 1, sleeps_after_keys)

    def test_restart_exit_then_resume_failure_is_never_resent(self):
        self.end_turn()
        live = self.live(status="idle")
        with self.assertRaises(control.Attention):
            self.run_restart(live, run_effects=["[]", "[]", control.Attention("Ghostty did not answer.")])
        state = control.read_json(control.state_path(SURFACE))
        self.assertTrue(state["restart"] and state["resumeSent"])
        self.assertEqual(len(live.key_times), 1)
        # Try Again only looks: the conversation isn't there, and the resume
        # command is never typed a second time.
        with patch.object(control, "ghostty_surface", return_value={"id": SURFACE, "pid": 90, "tty": "/dev/ttys1"}), \
             patch.object(control.ClaudeAdapter, "identify", side_effect=control.Attention("not claude")), \
             patch.object(control, "run") as runner:
            with self.assertRaises(control.Attention):
                control.retry(SURFACE)
            runner.assert_not_called()

    def test_restart_retry_from_checkpoint_exits_and_resumes(self):
        self.end_turn()
        op = self.operation("attention")
        op.data.update(restart=True, retryStage="checkpoint")
        op.publish()
        shell = {"pid": 90, "parent": 1, "tty": "/dev/ttys1", "start": "shell start", "command": "-/bin/zsh"}
        surface = {"id": SURFACE, "pid": 90, "tty": "/dev/ttys1", "name": "billing"}
        live = self.live(status="idle")
        with patch.object(control, "ghostty_surface", return_value=surface), \
             patch.object(control.ClaudeAdapter, "identify", side_effect=live.identify), \
             patch.object(control, "ghostty_keys", side_effect=live.keys), \
             patch.object(control.time, "sleep"), \
             patch.object(control, "process", side_effect=[shell, control.Attention("gone"), shell, shell, shell]), \
             patch.object(control, "run", side_effect=["[]", "[]", ""]):
            control.retry(SURFACE)
        self.assertEqual(len(live.key_times), 1)
        self.assertEqual(control.read_json(control.state_path(SURFACE))["phase"], "running")

    def test_restart_retry_after_a_completed_exit_resumes_without_exit_keys(self):
        shell = {"pid": 90, "parent": 1, "tty": "/dev/ttys1", "start": "shell start", "command": "-/bin/zsh"}
        surface = {"id": SURFACE, "pid": 90, "tty": "/dev/ttys1", "name": "billing"}
        op = self.operation("attention")
        op.data.update(restart=True, retryStage="stop", exitShell=shell)
        op.publish()
        live = self.live(status="idle")
        with patch.object(control, "ghostty_surface", return_value=surface), \
             patch.object(control.ClaudeAdapter, "identify", side_effect=live.identify), \
             patch.object(control, "ghostty_keys", side_effect=live.keys), \
             patch.object(control.time, "sleep"), \
             patch.object(control, "process", return_value=shell), \
             patch.object(control, "run", side_effect=["[]", "[]", ""]) as runner:
            control.retry(SURFACE)
            self.assertIn(SESSION, runner.call_args_list[2].args[0][-1])
        self.assertEqual(live.key_times, [])
        self.assertEqual(control.read_json(control.state_path(SURFACE))["phase"], "running")

    def test_turn_end_reads_past_bookkeeping_and_slash_commands_but_not_new_work(self):
        self.transcript.write_text("")
        self.assertFalse(control.turn_ended(self.transcript))
        self.end_turn()
        self.assertTrue(control.turn_ended(self.transcript))
        self.rows({"type": "user", "message": {"content": "<command-name>/mcp</command-name>"}},
                  {"type": "system", "subtype": "local_command"})
        self.assertTrue(control.turn_ended(self.transcript))
        self.rows({"type": "assistant", "isSidechain": True, "message": {"stop_reason": "tool_use", "content": []}})
        self.assertTrue(control.turn_ended(self.transcript), "A background agent's rows aren't the main turn")
        self.rows({"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": "x"}]}})
        self.assertFalse(control.turn_ended(self.transcript))
        self.transcript.write_text("")
        self.rows({"type": "assistant", "message": {"stop_reason": "end_turn", "content": [{"type": "text", "text": "x"}]}})
        self.assertFalse(control.turn_ended(self.transcript), "No end-of-turn marker yet")
        self.assertEqual(control.turn_state(self.transcript), "replied")
        self.rows({"type": "user", "message": {"content": "[Request interrupted by user]"}})
        self.assertEqual(control.turn_state(self.transcript), "ended", "Esc ends a turn")
        self.rows({"type": "user", "message": {"content": "carry on"}})
        self.assertEqual(control.turn_state(self.transcript), "working")
        # An automatic compaction after a finished turn (a real tail's shapes) is not a
        # new turn.
        self.transcript.write_text("")
        self.end_turn()
        self.rows({"type": "system", "subtype": "away_summary"},
                  {"type": "system", "subtype": "compact_boundary"},
                  {"type": "user", "isVisibleInTranscriptOnly": True, "isCompactSummary": True,
                   "message": {"role": "user", "content": "This session is being continued from a previous conversation…"}},
                  {"type": "system", "subtype": "informational"})
        self.assertEqual(control.turn_state(self.transcript), "ended", "A compaction isn't a turn")
        self.rows({"type": "user", "message": {"content": "next?"}})
        self.assertEqual(control.turn_state(self.transcript), "working", "A real message after it is")
        self.assertEqual(control.restart_wait_detail("busy", False), "Waiting for its reply…")
        self.assertEqual(control.restart_wait_detail("busy", True), "Waiting for background work…")
        self.assertEqual(control.restart_wait_detail("waiting", True), "Waiting to restart: Claude needs your input.")

    def test_restart_of_a_different_conversation_than_selected_is_refused_before_anything(self):
        shell, surface, busy, idle = self.restart_fixtures()
        with patch.object(control, "ghostty_surface", return_value=surface), \
             patch.object(control.ClaudeAdapter, "identify", return_value=idle), \
             patch.object(control, "ghostty_keys") as keys:
            with self.assertRaises(control.PreflightAttention):
                control.restart(SURFACE, expected_session="cccccccc-cccc-4ccc-8ccc-cccccccccccc", terminal_id=SURFACE)
            keys.assert_not_called()
        self.assertFalse(control.state_path(SURFACE).exists())

    def test_a_tab_whose_old_pause_was_resumed_elsewhere_can_restart(self):
        # After a Mac restart Resume All can reopen tabs in a new window; their old
        # "paused" records must not make Restart refuse.
        self.end_turn()
        control.write_json(control.state_path(SURFACE), {"surfaceID": SURFACE, "phase": "paused", "activities": [],
            "identity": {"provider": "claude", "sessionID": SESSION}, "terminalID": "old-terminal"})
        live = self.live(status="idle")
        state = self.run_restart(live)
        self.assertEqual(len(live.key_times), 1)
        self.assertEqual(state["phase"], "running")

    def test_a_pause_under_way_still_blocks_restart(self):
        shell, surface, busy, idle = self.restart_fixtures()
        control.write_json(control.state_path(SURFACE), {"surfaceID": SURFACE, "phase": "preparing", "activities": [],
            "identity": {"provider": "claude", "sessionID": SESSION}})
        with patch.object(control, "ghostty_surface", return_value=surface), \
             patch.object(control.ClaudeAdapter, "identify", return_value=idle), \
             patch.object(control, "ghostty_keys") as keys:
            with self.assertRaises(control.PreflightAttention):
                control.restart(SURFACE, expected_session=SESSION, terminal_id=SURFACE)
            keys.assert_not_called()

    def test_headless_claude_can_never_be_restarted(self):
        with patch.object(control, "ghostty_surface", return_value={"id": SURFACE, "pid": 100, "tty": "/dev/??"}), \
             patch.object(control, "process", return_value={"pid": 100, "tty": "/dev/??", "command": "/claude"}), \
             patch.object(control, "run") as runner, \
             patch.object(control, "ghostty_keys") as keys:
            with self.assertRaises(control.PreflightAttention):
                control.restart(SURFACE, expected_session=SESSION, terminal_id=SURFACE)
            runner.assert_not_called()
            keys.assert_not_called()
        self.assertFalse(control.state_path(SURFACE).exists())

    def test_restart_gives_up_after_the_time_limit_without_stopping_anything(self):
        shell, surface, busy, idle = self.restart_fixtures()
        control.write_json(self.root / "settings.json", {"version": 1, "providers": {"claude": {"timeoutMinutes": 1}}})
        clock = iter([1000.0, 1000.0, 1010.0, 1100.0, 1100.0, 1100.0, 1100.0])
        with patch.object(control, "ghostty_surface", return_value=surface), \
             patch.object(control.ClaudeAdapter, "identify", return_value=idle), \
             patch.object(control.ClaudeAdapter, "check", return_value=busy), \
             patch.object(control.time, "sleep"), \
             patch.object(control.time, "time", side_effect=lambda: next(clock, 1100.0)), \
             patch.object(control, "ghostty_keys") as keys:
            control.restart(SURFACE, expected_session=SESSION, terminal_id=SURFACE)
            keys.assert_not_called()
        state = control.read_json(control.state_path(SURFACE))
        self.assertEqual(state["phase"], "running")
        self.assertIn("Not restarted", state["notice"])

    def test_cancelled_restart_leaves_the_conversation_running(self):
        shell, surface, busy, idle = self.restart_fixtures()
        def check(*args, **kwargs):
            state = control.read_json(control.state_path(SURFACE))
            if state.get("retryStage") == "restart-wait" and not control.state_path(SURFACE).with_suffix(".cancel.json").exists():
                control.request_cancel(SURFACE, state["requestID"])
            return busy
        with patch.object(control, "ghostty_surface", return_value=surface), \
             patch.object(control.ClaudeAdapter, "identify", return_value=idle), \
             patch.object(control.ClaudeAdapter, "check", side_effect=check), \
             patch.object(control.time, "sleep"), \
             patch.object(control, "ghostty_keys") as keys:
            control.restart(SURFACE, expected_session=SESSION, terminal_id=SURFACE)
            keys.assert_not_called()
        state = control.read_json(control.state_path(SURFACE))
        self.assertEqual(state["phase"], "running")
        self.assertIn("Restart cancelled", state["detail"])

    def test_restart_retry_after_uncertain_resume_never_resends(self):
        op = self.operation("attention")
        op.data.update(restart=True, retryStage="resume", resumeSent=True)
        op.publish()
        with patch.object(control, "ghostty_surface", return_value={"id": SURFACE, "pid": 90, "tty": "/dev/ttys1"}), \
             patch.object(control.ClaudeAdapter, "identify", side_effect=control.Attention("not claude")), \
             patch.object(control, "run") as runner:
            with self.assertRaises(control.Attention):
                control.retry(SURFACE)
            runner.assert_not_called()

    def test_restart_cannot_start_over_an_unfinished_pause(self):
        op = self.operation("stopping")  # a finished pause whose conversation runs again may restart
        before = op.path.read_bytes()
        shell, surface, busy, idle = self.restart_fixtures()
        with patch.object(control, "ghostty_surface", return_value=surface), \
             patch.object(control.ClaudeAdapter, "identify", return_value=idle):
            with self.assertRaises(control.PreflightAttention):
                control.restart(SURFACE, expected_session=SESSION, terminal_id=SURFACE)
        self.assertEqual(op.path.read_bytes(), before)



class ResumeTitleTests(unittest.TestCase):
    # A resumed tab is titled only with a title the user set themselves, never the
    # program's own changing title.
    def test_no_override_sets_no_title(self):
        self.assertEqual(control.resume_title(None), "")
        self.assertEqual(control.resume_title(""), "")

    def test_override_is_restored_exactly(self):
        self.assertEqual(control.resume_title("Work notes"), "Work notes")
        self.assertEqual(control.resume_title("✅ release"), "✅ release")

    def test_claude_mark_is_dropped(self):
        self.assertEqual(control.resume_title("✳ ops"), "ops")
        self.assertEqual(control.resume_title("◐ intermission"), "intermission")

    def test_applescript_sets_title_only_when_given(self):
        calls = []
        def fake_run(args, **kwargs):
            calls.append(args)
            return "11111111-2222-3333-4444-555555555555"
        identity = {"cwd": "/tmp", "surface": {"windowID": "w"}}
        with patch.object(control, "run", side_effect=fake_run):
            control.create_resume_terminal(identity, None)
            control.create_resume_terminal(identity, "✳ ops")
        self.assertIn('if (item 3 of argv) is not "" then set name override', calls[0][2])
        self.assertEqual(calls[0][-1], "")
        self.assertEqual(calls[1][-1], "ops")


if __name__ == "__main__":
    unittest.main()

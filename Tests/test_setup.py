"""Installing, updating and going back, with stand-ins for the build and the running app."""
from pathlib import Path
import subprocess
import tempfile
import unittest

SETUP = Path(__file__).parent.parent / "scripts/setup.sh"
# An app here is a folder holding its name; one that says BROKEN isn't a complete copy.
STAND_INS = """
valid() { [ -f "$1/id" ] && [ "$(cat "$1/id")" != BROKEN ]; }
quiesce() { [ ! -f "$HOME/busy" ]; }
start() { [ ! -f "$HOME/wont-start" ] || [ "$(cat "$app/id")" != "$(cat "$HOME/wont-start")" ]; }
"""


class SetupTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.home = Path(folder.name)
        self.app = self.home / "Applications/Intermission.app"
        self.data = self.home / "Library/Application Support/Intermission"
        self.data.mkdir(parents=True)
        (self.data / "settings.json").write_text("mine")

    def run_setup(self, commands, ok=True):
        script = f'source "{SETUP}"\n{STAND_INS}\nset +e\n{commands}'
        result = subprocess.run(["/bin/bash", "-c", script], capture_output=True, text=True,
                                env={"HOME": str(self.home), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "INTERMISSION_SETUP_FUNCTIONS_ONLY": "1"})
        self.assertEqual(result.returncode == 0, ok, result.stdout + result.stderr)
        self.assertEqual((self.data / "settings.json").read_text(), "mine")
        return result.stdout + result.stderr

    def built(self, name):
        folder = self.home / ("built-" + name)
        folder.mkdir(exist_ok=True)
        (folder / "id").write_text(name)
        (self.home / (name + ".txt")).write_text("version " + name)
        return f'begin; swap "{folder}" "{self.home}/{name}.txt"'

    def ids(self):
        read = lambda path: path.read_text() if path.exists() else None
        return read(self.app / "id"), read(self.data / "previous-app/app/id")

    def assert_tidy(self):
        left = [p.name for p in [*self.app.parent.iterdir(), *self.data.iterdir()] if p.name.endswith((".new", ".old", ".part"))]
        self.assertEqual(left, [])

    def test_update_then_back_then_forward_again(self):
        self.run_setup(self.built("one"))
        self.assertEqual(self.ids(), ("one", None))
        self.run_setup(self.built("two"))
        self.assertEqual(self.ids(), ("two", "one"))
        self.run_setup("rollback")
        self.assertEqual(self.ids(), ("one", "two"))
        self.assertEqual((self.data / "installed.txt").read_text(), "version one")
        self.run_setup("rollback")
        self.assertEqual(self.ids(), ("two", "one"))
        self.assert_tidy()

    def test_a_failed_copy_changes_nothing_and_a_retry_keeps_the_good_app(self):
        self.run_setup(self.built("one"))
        self.run_setup(self.built("two"))
        half = 'ditto() { mkdir -p "$2"; echo BROKEN > "$2/id"; return 1; }\n'
        self.run_setup(half + self.built("three"), ok=False)
        self.assertEqual(self.ids(), ("two", "one"))
        self.run_setup('ditto() { mkdir -p "$2"; echo BROKEN > "$2/id"; }\n' + self.built("three"), ok=False)
        self.assertEqual(self.ids(), ("two", "one"))
        self.run_setup(half + "rollback", ok=False)
        self.assertEqual(self.ids(), ("two", "one"))
        self.run_setup(self.built("three"))
        self.assertEqual(self.ids(), ("three", "two"))
        self.run_setup("rollback")
        self.assertEqual(self.ids(), ("two", "three"))
        self.assert_tidy()

    def interrupted(self, where, commands):
        """Runs the commands, killing the shell when it reaches `where`; whether it did."""
        return subprocess.run(["/bin/bash", "-c", f'source "{SETUP}"\n{STAND_INS}\nset +e\n{where}\n{commands}'],
                       env={"HOME": str(self.home), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "INTERMISSION_SETUP_FUNCTIONS_ONLY": "1"},
                       capture_output=True).returncode == -9

    def fresh(self):
        for path in (self.app, self.data / "previous-app"):
            subprocess.run(["rm", "-rf", str(path)], check=True)
        (self.data / "installed.txt").unlink(missing_ok=True)
        (self.home / "wont-start").unlink(missing_ok=True)
        self.run_setup(self.built("one"))
        self.run_setup(self.built("two"))

    def assert_records_match(self):
        app, previous = self.ids()
        self.assertEqual((self.data / "installed.txt").read_text(), "version " + app)
        self.assertEqual((self.data / "previous-app/installed.txt").read_text(), "version " + previous)

    def test_killed_before_or_after_any_step_the_good_apps_are_never_lost(self):
        kills = 0
        for command in ("mv", "cp", "rm", "start"):
            for when in ("before", "after"):
                for starts in (True, False):
                    step = 1
                    while self.killed_at(command, step, when, starts):
                        step += 1
                        kills += 1
        self.assertGreater(kills, 60)

    def killed_at(self, command, step, when, starts):
        with self.subTest(command=command, step=step, when=when, starts=starts):
            self.fresh()
            if not starts:
                (self.home / "wont-start").write_text("three")
            real = "command " + command if command != "start" else "really_start"
            copy = 'eval "really_$(declare -f start)"\n' if command == "start" else ""
            kill = f'[ $n = {step} ] && kill -9 $$'
            body = f'{kill}; {real} "$@"' if when == "before" else f'{real} "$@"; local r=$?; {kill}; return $r'
            killed = self.interrupted(f'{copy}n=0; {command}() {{ n=$((n+1)); {body}; }}', self.built("three"))
            self.run_setup("begin")
            self.assertIn(self.ids(), [("two", "one"), ("three", "two")] if starts else [("two", "one")])
            self.assert_records_match()
            # Another update and a way back still work.
            installed = self.ids()[0]
            self.run_setup(self.built("four"))
            self.assertEqual(self.ids(), ("four", installed))
            self.run_setup("rollback")
            self.assertEqual(self.ids(), (installed, "four"))
            self.assert_records_match()
            self.assert_tidy()
            return killed
        return False

    def unrecorded(self):
        return sorted(path.read_text() for path in self.data.glob("unrecorded-app-*/app/id"))

    def test_an_app_setup_didnt_install_is_put_aside_never_deleted(self):
        self.app.mkdir(parents=True)
        (self.app / "id").write_text("by hand")
        self.assertIn("To return to it", self.run_setup(self.built("one")))
        self.assertEqual((self.ids(), self.unrecorded()), (("one", None), ["by hand"]))
        self.run_setup(self.built("two"))
        self.assertEqual((self.ids(), self.unrecorded()), (("two", "one"), ["by hand"]))
        # Nor does one take the place of the app rollback returns to.
        (self.data / "installed.txt").unlink()
        self.run_setup(self.built("three"))
        self.assertEqual((self.ids(), self.unrecorded()), (("three", "one"), ["by hand", "two"]))
        self.assert_tidy()

    def test_the_printed_way_back_leaves_that_app_unrecorded(self):
        self.run_setup(self.built("one"))
        self.run_setup(self.built("two"))
        (self.app / "id").write_text("by hand")
        (self.data / "installed.txt").unlink()
        said = self.run_setup(self.built("three"))
        self.assertEqual((self.ids(), self.unrecorded()), (("three", "one"), ["by hand"]))
        subprocess.run(["/bin/bash", "-ec", said.split("quit Intermission, then: ")[1]], check=True)
        self.assertEqual((self.ids(), (self.data / "installed.txt").exists()), (("by hand", "one"), False))
        # The next install puts it aside again, and the verified app is still the way back.
        self.run_setup(self.built("four"))
        self.assertEqual((self.ids(), self.unrecorded()), (("four", "one"), ["by hand", "by hand"]))
        self.assert_records_match()
        self.run_setup("rollback")
        self.assertEqual(self.ids(), ("one", "four"))
        self.assert_records_match()

    def test_a_first_install_killed_once_it_started_isnt_lost_to_the_next(self):
        self.interrupted('write() { kill -9 $$; }', self.built("one"))
        self.assertEqual(self.ids(), ("one", None))
        self.run_setup(self.built("two"))
        self.assertEqual((self.ids(), self.unrecorded()), (("two", None), ["one"]))
        self.assert_tidy()

    def test_an_app_that_wont_start_gives_way_to_the_one_before(self):
        self.run_setup(self.built("one"))
        self.run_setup(self.built("two"))
        (self.home / "wont-start").write_text("three")
        self.run_setup(self.built("three"), ok=False)
        self.assertEqual(self.ids(), ("two", "one"))
        self.assertEqual((self.data / "installed.txt").read_text(), "version two")
        self.assert_tidy()

    def test_while_the_app_is_busy_nothing_changes(self):
        self.run_setup(self.built("one"))
        self.run_setup(self.built("two"))
        (self.home / "busy").touch()
        self.run_setup(self.built("three"), ok=False)
        self.run_setup("rollback", ok=False)
        self.assertEqual(self.ids(), ("two", "one"))
        self.assert_tidy()

    def test_one_run_at_a_time_however_they_meet(self):
        env = {"HOME": str(self.home), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "INTERMISSION_SETUP_FUNCTIONS_ONLY": "1"}
        script = f'source "{SETUP}"\n{STAND_INS}\nset +e\nbegin\necho in; sleep 1.5'
        runs = [subprocess.Popen(["/bin/bash", "-c", script], env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True) for _ in range(6)]
        said = [run.communicate()[0] for run in runs]
        self.assertEqual(sum("in\n" == text for text in said), 1, said)
        self.assertEqual(sum("already running" in text for text in said), 5, said)
        # One that was killed holds nothing.
        self.interrupted("", "begin; kill -9 $$")
        self.run_setup(self.built("one"))
        self.assertEqual(self.ids(), ("one", None))

    def test_not_knowing_what_is_running_stops_it(self):
        self.run_setup(self.built("one"))
        real = "unset -f quiesce; eval \"$(sed -n '/^quiesce() {/,/^}/p' '" + str(SETUP) + "')\"\n"
        for which in ("Intermission", "session_control"):
            with self.subTest(which=which):
                broken = 'pgrep() { case "$*" in *' + which + '*) return 2 ;; esac; return 1; }\n'
                self.assertIn("won't say what's running", self.run_setup(real + broken + self.built("two"), ok=False))
                self.assertEqual(self.ids(), ("one", None))
        self.run_setup(real + "pgrep() { return 1; }\n" + self.built("two"))
        self.assertEqual(self.ids(), ("two", "one"))


if __name__ == "__main__":
    unittest.main()

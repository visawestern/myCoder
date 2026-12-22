"""Offline tests of the 6.3 guard; no real preferences or Swift test execution."""

import contextlib
from io import StringIO
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import verify_test_defaults as guard


class TestDefaultsGuardTests(unittest.TestCase):
    def test_domain_and_plist_probes_only_include_exact_test_prefix(self):
        with tempfile.TemporaryDirectory() as directory:
            home = Path(directory)
            preferences = home / "Library" / "Preferences"
            by_host = preferences / "ByHost"
            by_host.mkdir(parents=True)
            (preferences / "com.mycoder.tests.file.plist").touch()
            (by_host / "com.mycoder.tests.host.plist").touch()
            (preferences / "com.mycoder.tests-original.plist").touch()
            (preferences / "com.mycoder.tests.non-pref.tmp").touch()
            completed = SimpleNamespace(
                stdout="normal.domain, com.mycoder.tests, com.mycoder.tests.live, com.mycoder.testserver"
            )
            with patch.object(guard.subprocess, "run", return_value=completed) as command:
                self.assertEqual(guard.preference_residues(home), {
                    "com.mycoder.tests", "com.mycoder.tests.live",
                    "com.mycoder.tests.file", "com.mycoder.tests.host",
                })
            command.assert_called_once_with(
                ["/usr/bin/defaults", "domains"], check=True, capture_output=True,
                text=True, timeout=10,
            )

    def test_a_failing_defaults_probe_cannot_be_seen_as_empty(self):
        with patch.object(guard.subprocess, "run", side_effect=subprocess.CalledProcessError(1, "defaults")):
            with self.assertRaises(subprocess.CalledProcessError):
                guard.preference_residues(Path("/synthetic"))

    def run_verified(self, observations, exit_codes=(0, 0)):
        output = StringIO()
        root = Path("/synthetic-checkout")
        env = dict.fromkeys(guard.OPT_INS, "1")
        with contextlib.redirect_stdout(output), patch.dict(os.environ, env), \
                patch.object(guard, "preference_residues", side_effect=observations), \
                patch.object(guard.subprocess, "run", side_effect=[
                    SimpleNamespace(returncode=code) for code in exit_codes
                ]) as command, patch.object(guard.time, "sleep"):
            try:
                guard.verify(Path("/synthetic-home"), root)
            except ValueError as error:
                return command, output.getvalue(), str(error)
        return command, output.getvalue(), None

    def test_clean_both_runs_use_full_entry_points_and_disable_opt_ins(self):
        command, output, error = self.run_verified([set()] * 12)
        self.assertIsNone(error)
        self.assertEqual([call.args[0] for call in command.call_args_list], [
            ["/synthetic-checkout/scripts/run-tests-only.sh", "--all"],
            ["/synthetic-checkout/scripts/test-parallel.sh"],
        ])
        for call in command.call_args_list:
            self.assertEqual(call.kwargs["cwd"], Path("/synthetic-checkout"))
            self.assertTrue(set(guard.OPT_INS).isdisjoint(call.kwargs["env"]))
        self.assertEqual(output.count("0 тестовых доменов"), 4)

    def test_inherited_qa_and_artifact_paths_cannot_change_either_run(self):
        # Explicitly name the switches used by the Swift fixtures rather than
        # deriving the inputs from the verifier's deny list.
        overrides = {
            "MYCODER_QA_NATIVE_DIRECT_CONSOLE": "1",
            "MYCODER_QA_FIXTURE_ROOT": "/synthetic/old-run",
            "MYCODER_TEST_TMP": "/synthetic/shared-db",
            "TMPDIR": "/synthetic/shared-root",
            "MYCODER_DEFAULTS_MANIFEST": "/synthetic/shared-manifest",
            "MYCODER_PROMPT_MEASURE_DIR": "/synthetic/measurement",
            "KEEP_FAKE_SANDBOX": "1",
        }
        with patch.dict(os.environ, {**overrides, "DEVELOPER_DIR": "/synthetic/Swift"}):
            command, _, error = self.run_verified([set()] * 12)
        self.assertIsNone(error)
        self.assertEqual(command.call_count, 2)
        for call in command.call_args_list:
            env = call.kwargs["env"]
            self.assertEqual(env["DEVELOPER_DIR"], "/synthetic/Swift")
            self.assertEqual(set(overrides).intersection(env), set())

    def test_prefilled_profile_refuses_to_run_any_suite(self):
        command, _, error = self.run_verified([{"com.mycoder.tests.old"}])
        command.assert_not_called()
        self.assertIn("com.mycoder.tests.old", error)

    def test_late_residue_stops_before_second_run_even_if_first_passed(self):
        samples = [set(), set(), set(), {"com.mycoder.tests.late"}, set(), set()]
        command, _, error = self.run_verified(samples)
        command.assert_called_once()
        self.assertIn("com.mycoder.tests.late", error)

    def test_residue_from_parallel_run_fails_guard(self):
        command, _, error = self.run_verified([set()] * 11 + [{"com.mycoder.tests.parallel"}])
        self.assertEqual(command.call_count, 2)
        self.assertIn("com.mycoder.tests.parallel", error)

    def test_failed_test_process_cannot_pass_when_no_domains_are_left(self):
        command, output, error = self.run_verified([set()] * 6, exit_codes=(124,))
        command.assert_called_once()
        self.assertIn("После прогона (обычный): 0", output)
        self.assertIn("124", error)

    def test_full_runner_preserves_swift_exit_and_does_not_ignore_cleanup_failure(self):
        with tempfile.TemporaryDirectory(prefix="mycoder-full-test-defaults-") as temp:
            root = Path(temp)
            scripts = root / "scripts"
            scripts.mkdir()
            wrapper = scripts / "run-tests-only.sh"
            shutil.copy2(Path(__file__).with_name(wrapper.name), wrapper)
            swift = root / "swift"
            swift.write_text(
                "#!/usr/bin/env python3\n"
                "import json, os, sys\n"
                "from pathlib import Path\n"
                "assert 'MYCODER_SCOPED_TEST_TARGET' not in os.environ\n"
                "manifest = Path(os.environ['MYCODER_DEFAULTS_MANIFEST'])\n"
                "(manifest / 'swift-ran').touch()\n"
                "print(json.dumps([str(manifest), sys.argv[1:]]))\n"
                "sys.exit(int(os.environ['FIXTURE_SWIFT_EXIT']))\n",
                encoding="utf-8",
            )
            swift.chmod(0o755)
            (scripts / "finish_test_defaults.py").write_text(
                "import os, sys\n"
                "from pathlib import Path\n"
                "assert (Path(sys.argv[1]) / 'swift-ran').is_file()\n"
                "print('fixture cleanup ran', file=sys.stderr)\n"
                "sys.exit(int(os.environ['FIXTURE_CLEANUP_EXIT']))\n",
                encoding="utf-8",
            )
            for swift_exit, cleanup_exit, expected in ((0, 0, 0), (124, 0, 124), (0, 3, 3), (124, 3, 124)):
                with self.subTest(swift_exit=swift_exit, cleanup_exit=cleanup_exit):
                    env = {**os.environ, "PATH": f"{root}:{os.environ['PATH']}", "TMPDIR": str(root),
                           "MYCODER_SCOPED_TEST_TARGET": "MyCoderCoreTests",
                           "FIXTURE_SWIFT_EXIT": str(swift_exit), "FIXTURE_CLEANUP_EXIT": str(cleanup_exit)}
                    result = subprocess.run([str(wrapper), "--all"], env=env, cwd=root,
                                            capture_output=True, text=True, timeout=10)
                    manifest, args = json.loads(result.stdout)
                    self.assertEqual(args, ["test", "--jobs", "8", "--disable-sandbox", "--skip",
                                            r"^myCoderManualTests\."])
                    self.assertIn("fixture cleanup ran", result.stderr)
                    self.assertFalse(Path(manifest).exists())
                    self.assertEqual(result.returncode, expected, result.stderr)

    def test_full_runner_never_reuses_a_failed_runs_project_databases(self):
        with tempfile.TemporaryDirectory(prefix="mycoder-full-isolation-") as temp:
            root = Path(temp)
            scripts = root / "scripts"
            scripts.mkdir()
            for name in ("run-tests-only.sh", "finish_test_defaults.py"):
                shutil.copy2(Path(__file__).with_name(name), scripts / name)
            swift = root / "swift"
            swift.write_text(
                "#!/usr/bin/env python3\n"
                "import json, os, sqlite3, sys\n"
                "from pathlib import Path\n"
                "# Match ProjectDatabaseManager's test root and both database paths.\n"
                "tmp = Path(os.environ['TMPDIR'])\n"
                "storage = Path(os.environ.get('MYCODER_TEST_TMP', os.environ['TMPDIR']))\n"
                "manifest = Path(os.environ['MYCODER_DEFAULTS_MANIFEST'])\n"
                "counts = []\n"
                "for db in (storage / 'mycoder-test-global.db',\n"
                "           storage / 'mycoder-tests/default-home/.mycoder/mycoder.db'):\n"
                "    db.parent.mkdir(parents=True, exist_ok=True)\n"
                "    with sqlite3.connect(db) as conn:\n"
                "        conn.execute('CREATE TABLE IF NOT EXISTS probe (owner TEXT NOT NULL)')\n"
                "        counts.append(conn.execute('SELECT count(*) FROM probe').fetchone()[0])\n"
                "        conn.execute('INSERT INTO probe VALUES (?)', (os.environ['FIXTURE_OWNER'],))\n"
                "print(json.dumps([str(tmp), str(storage), str(manifest), counts]))\n"
                "sys.exit(int(os.environ['FIXTURE_EXIT']))\n",
                encoding="utf-8",
            )
            swift.chmod(0o755)
            caller_tmp = root / "caller tmp"
            caller_storage = root / "caller storage"
            caller_tmp.mkdir()
            caller_storage.mkdir()
            for inherit_database_path in (False, True):
                with self.subTest(inherited_database_path=inherit_database_path):
                    env = {**os.environ, "PATH": f"{root}:{os.environ['PATH']}", "TMPDIR": str(caller_tmp)}
                    if inherit_database_path:
                        env["MYCODER_TEST_TMP"] = str(caller_storage)
                    else:
                        env.pop("MYCODER_TEST_TMP", None)
                    opened = []
                    for owner, exit_code in (("failed", 17), ("next", 0)):
                        result = subprocess.run(
                            [str(scripts / "run-tests-only.sh"), "--all"],
                            env={**env, "FIXTURE_OWNER": owner, "FIXTURE_EXIT": str(exit_code)},
                            cwd=root, capture_output=True, text=True, timeout=10,
                        )
                        self.assertEqual(result.returncode, exit_code, result.stderr)
                        tmp, storage, manifest, counts = json.loads(result.stdout)
                        opened.append((tmp, storage, manifest, counts))
                    self.assertEqual([record[3] for record in opened], [[0, 0], [0, 0]])
                    first, second = opened
                    self.assertNotEqual(first[1], second[1])
                    for tmp, storage, manifest, _ in opened:
                        self.assertEqual(tmp, storage)
                        self.assertEqual(storage, manifest)
                        self.assertFalse(Path(storage).exists())
                    self.assertEqual(list(caller_tmp.iterdir()), [])
                    self.assertEqual(list(caller_storage.iterdir()), [])

    def test_foundation_home_cannot_write_outside_the_measured_profile(self):
        # Execute harmless stand-in test runners, not the native suite. They
        # model a Foundation subprocess following CFFIXED_USER_HOME rather
        # than HOME. A passwd-home-only scan sees neither write.
        with tempfile.TemporaryDirectory(prefix="mycoder-profile-proof-") as directory:
            root = Path(directory)
            profile, redirected = root / "profile", root / "alternate"
            for home in (profile, redirected):
                (home / "Library" / "Preferences").mkdir(parents=True)
            for _, (name, *_) in guard.RUNS:
                script = root / name
                script.parent.mkdir(exist_ok=True)
                script.write_text(
                    '#!/usr/bin/env python3\n'
                    'import os\n'
                    'from pathlib import Path\n'
                    'home = Path(os.environ["CFFIXED_USER_HOME"])\n'
                    'prefs = home / "Library" / "Preferences"\n'
                    '(prefs / ("com.mycoder.tests." + Path(__file__).stem + ".plist")).touch()\n',
                    encoding="utf-8",
                )
                script.chmod(0o755)

            def files_only(home):
                return {
                    path.stem for path in (home / "Library" / "Preferences").glob("*.plist")
                    if guard.matches_prefix(path.stem)
                }

            output, errors = StringIO(), StringIO()
            account = SimpleNamespace(pw_dir=str(profile), pw_name="synthetic")
            with patch.object(guard, "ROOT", root), \
                    patch.object(guard.platform, "system", return_value="Darwin"), \
                    patch.object(guard.os, "getuid", return_value=501), \
                    patch.object(guard.os, "geteuid", return_value=501), \
                    patch.object(guard.pwd, "getpwuid", return_value=account), \
                    patch.dict(os.environ, {"HOME": str(profile), "CFFIXED_USER_HOME": str(redirected)}), \
                    patch.object(guard, "preference_residues", side_effect=files_only) as probe, \
                    patch.object(guard.time, "sleep"), contextlib.redirect_stdout(output), \
                    contextlib.redirect_stderr(errors):
                result = guard.main(["--isolated-profile", "synthetic"])
            outcome = (result, probe.call_count, len(files_only(redirected)))
            self.assertEqual(outcome, (1, 0, 0), output.getvalue())
            self.assertIn("CFFIXED_USER_HOME", errors.getvalue())

    def test_home_variables_must_resolve_from_a_fixed_location(self):
        with tempfile.TemporaryDirectory(prefix="mycoder-profile-path-") as directory:
            profile = Path(directory).resolve()
            account = SimpleNamespace(pw_dir=str(profile), pw_name="synthetic")
            with patch.object(guard.platform, "system", return_value="Darwin"), \
                    patch.object(guard.os, "getuid", return_value=501), \
                    patch.object(guard.os, "geteuid", return_value=501), \
                    patch.object(guard.pwd, "getpwuid", return_value=account):
                with patch.dict(os.environ, {"HOME": str(profile), "CFFIXED_USER_HOME": str(profile)}):
                    self.assertEqual(guard.validated_home("synthetic"), profile)
                    os.environ.pop("CFFIXED_USER_HOME")
                    self.assertEqual(guard.validated_home("synthetic"), profile)
                relative_home = os.path.relpath(profile)
                for key, value in (("HOME", relative_home),
                                   ("CFFIXED_USER_HOME", relative_home),
                                   ("CFFIXED_USER_HOME", "")):
                    with self.subTest(key=key, value=value):
                        env = {"HOME": str(profile), "CFFIXED_USER_HOME": str(profile)}
                        env[key] = value
                        with patch.dict(os.environ, env), self.assertRaisesRegex(ValueError, key):
                            guard.validated_home("synthetic")

    def test_platform_and_user_guards(self):
        with patch.object(guard.platform, "system", return_value="Linux"):
            with self.assertRaisesRegex(ValueError, "macOS"):
                guard.validated_home("testing")
        account = SimpleNamespace(pw_dir="/Users/testing", pw_name="testing")
        with patch.object(guard.platform, "system", return_value="Darwin"), \
                patch.object(guard.os, "getuid", return_value=501), \
                patch.object(guard.os, "geteuid", return_value=501), \
                patch.object(guard.pwd, "getpwuid", return_value=account):
            with patch.dict(os.environ, {"HOME": "/Users/testing"}, clear=True):
                self.assertEqual(guard.validated_home("testing"), Path("/Users/testing"))
                with self.assertRaisesRegex(ValueError, "имя"):
                    guard.validated_home("different")
            with patch.dict(os.environ, {"HOME": "/tmp/looks-isolated"}):
                with self.assertRaisesRegex(ValueError, "HOME"):
                    guard.validated_home("testing")


if __name__ == "__main__":
    unittest.main()

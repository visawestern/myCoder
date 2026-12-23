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
import test_verify_parallel_series as shard_fixture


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

    def test_preference_names_never_follow_symlinked_directories_or_files(self):
        for part in ("Library", "Library/Preferences", "Library/Preferences/ByHost",
                     "Library/Preferences/synthetic.plist"):
            with self.subTest(part=part), tempfile.TemporaryDirectory(prefix="mc-pref-link-") as folder:
                scratch = Path(folder)
                profile, outside = scratch / "profile", scratch / "outside"
                profile.mkdir()
                outside.mkdir()
                link = profile / part
                link.parent.mkdir(parents=True, exist_ok=True)
                link.symlink_to(outside, target_is_directory=True)
                with patch.object(guard.subprocess, "run", return_value=SimpleNamespace(stdout="")) as defaults:
                    with self.assertRaisesRegex(ValueError, "перенаправлен|является ссылкой"):
                        guard.preference_residues(profile)
                    defaults.assert_not_called()
                self.assertEqual(list(outside.iterdir()), [])

    def test_a_failing_defaults_probe_cannot_be_seen_as_empty(self):
        with patch.object(guard.subprocess, "run", side_effect=subprocess.CalledProcessError(1, "defaults")):
            with self.assertRaises(subprocess.CalledProcessError):
                guard.preference_residues(Path("/synthetic"))

    def test_normal_receipt_rejects_malformed_xctest_durations(self):
        with tempfile.TemporaryDirectory(prefix="mc-defaults-receipt-") as folder:
            root = Path(folder)
            log, xunit, discovery = (root / name for name in ("normal.log", "normal.xml", "list.txt"))
            discovery.write_text(
                "FixtureTests.Demo/testSync\nFixtureTests.Demo/testSkipped\n"
                "FixtureTests.Demo/asyncTest()\n", encoding="utf-8",
            )
            xunit.write_text(
                '<testsuites><testsuite name="TestResults" tests="1" skipped="0" failures="0" errors="0">'
                '<testcase classname="FixtureTests.Demo" name="asyncTest()" time="0.001"/>'
                '</testsuite></testsuites>', encoding="utf-8",
            )
            valid = (
                "Test Case '-[FixtureTests.Demo testSync]' started.\n"
                "Test Case '-[FixtureTests.Demo testSync]' passed (0.001 seconds).\n"
                "Test Case '-[FixtureTests.Demo testSkipped]' started.\n"
                "Test Case '-[FixtureTests.Demo testSkipped]' skipped (0.000 seconds).\n"
            )
            log.write_text(valid, encoding="utf-8")
            self.assertEqual(guard.inspect_normal(log, xunit, discovery)["automatic_count"], 3)
            for marker in ("passed (0.001", "skipped (0.000"):
                for duration in (".", "1.2.3", "9" * 309):
                    with self.subTest(marker=marker, duration=duration):
                        log.write_text(valid.replace(marker, marker.split("(")[0] + "(" + duration),
                                       encoding="utf-8")
                        with self.assertRaisesRegex(guard.series_proof.Incomplete,
                                                    "invalid XCTest duration"):
                            guard.inspect_normal(log, xunit, discovery)

    def run_verified(self, observations, exit_codes=(0, 0)):
        output = StringIO()
        env = dict.fromkeys(guard.OPT_INS, "1")
        modes = [{"automatic_sha256": "f", "automatic_count": 42, "evidence_sha256": {}} if not code else
                 ValueError(f"код выхода {code}") for code in exit_codes]
        with tempfile.TemporaryDirectory(prefix="mc-defaults-verify-") as root_path:
            root = Path(root_path).resolve()
            with contextlib.redirect_stdout(output), patch.dict(os.environ, env), \
                    patch.object(guard, "preference_residues", side_effect=observations), \
                    patch.object(guard, "inspect_normal", return_value={"evidence_sha256": {}}), \
                    patch.object(guard.series_proof, "inspect_report", return_value={"evidence_sha256": {}}), \
                    patch.object(guard, "execute_mode", side_effect=modes) as command, \
                    patch.object(guard.series_proof, "command", return_value="a" * 40), \
                    patch.object(guard.series_proof, "check_checkout"), \
                    patch.object(guard.series_proof, "native_host", return_value={"synthetic": True}), \
                    patch.object(guard.time, "sleep"):
                try:
                    guard.verify(Path("/synthetic-home"), root)
                except ValueError as error:
                    return command, output.getvalue(), str(error)
        return command, output.getvalue(), None

    def test_clean_both_runs_use_full_entry_points_and_disable_opt_ins(self):
        command, output, error = self.run_verified([set()] * 12)
        self.assertIsNone(error)
        self.assertEqual([call.args[2:4] for call in command.call_args_list], [
            ("scripts/run-tests-only.sh", ["--all"]),
            ("scripts/test-parallel.sh", []),
        ])
        for call in command.call_args_list:
            env = call.args[4]
            self.assertTrue((set(guard.OPT_INS) - {"WATCHDOG_SWEEP_ORPHANS"}).isdisjoint(env))
            self.assertEqual(env["WATCHDOG_SWEEP_ORPHANS"], "0")
            self.assertEqual(env["GIT_ALLOW_PROTOCOL"], "file")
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
            env = call.args[4]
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

    def test_runner_failure_and_residue_are_both_reported(self):
        command, _, error = self.run_verified(
            [set()] * 5 + [{"com.mycoder.tests.late"}], exit_codes=(124,)
        )
        command.assert_called_once()
        self.assertIn("124", error)
        self.assertIn("com.mycoder.tests.late", error)

    def test_wrong_or_short_expected_revision_fails_before_any_probe(self):
        for expected in ("b" * 40, "a" * 7):
            with self.subTest(expected=expected), \
                    patch.object(guard.series_proof, "command", return_value="a" * 40), \
                    patch.object(guard.series_proof, "check_checkout") as checkout, \
                    patch.object(guard, "preference_residues") as preferences, \
                    patch.object(guard, "execute_mode") as command:
                with self.assertRaisesRegex(ValueError, "SHA"):
                    guard.verify(Path("/fixture-profile"), Path("/fixture-checkout"), expected)
                checkout.assert_not_called()
                preferences.assert_not_called()
                command.assert_not_called()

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

    def test_real_shell_entry_points_require_full_evidence_and_keep_existing_logs(self):
        # The actual wrappers run; only Swift/watchdog and domain reads use
        # deterministic synthetic fixtures. This is not a macOS receipt.
        normal_swift = r"""
if "--scratch-path" in sys.argv and "normal" in Path(sys.argv[sys.argv.index("--scratch-path") + 1]).parts:
    args = sys.argv[1:]
    build = Path(args[args.index("--scratch-path") + 1])
    assert os.environ["WATCHDOG_SWEEP_ORPHANS"] == "0"
    assert "MYCODER_NATIVE_SERIES_ATTEMPT" not in os.environ
    if args[:3] == ["test", "list", "--skip-build"]:
        assert (build / "marker").is_file()
        print("FixtureTests.Demo/testSync")
        print("FixtureTests.Demo/asyncTest()/Tests/Demo.swift:42:10")
        print("myCoderManualTests.Excluded/manual()")
        if Path(".build/mode").read_text() == "different-revision":
            import subprocess
            Path("Package.swift").write_text("// second isolated fixture revision\n")
            subprocess.run(["git", "add", "Package.swift"], check=True)
            subprocess.run(["git", "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                            "-c", "commit.gpgSign=false", "commit", "-qm", "drift"], check=True)
        raise SystemExit(0)
    assert args[:4] == ["test", "--jobs", "8", "--disable-sandbox"], args
    assert args[args.index("--skip") + 1] == r"^myCoderManualTests\."
    xunit = Path(args[args.index("--xunit-output") + 1])
    build.mkdir()
    (build / "marker").touch()
    mode = Path(".build/mode").read_text()
    print("Test Case '-[FixtureTests.Demo testSync]' started.")
    if mode != "torn-normal":
        print("Test Case '-[FixtureTests.Demo testSync]' passed (0.001 seconds).")
    if mode != "missing-normal":
        xunit.with_name(xunit.stem + "-swift-testing.xml").write_text(
            '<testsuites><testsuite name="TestResults" tests="1" skipped="0" failures="0" errors="0">'
            '<testcase classname="FixtureTests.Demo" name="asyncTest()" time="0.001"/>'
            '</testsuite></testsuites>'
        )
    raise SystemExit(0)
"""
        # Insert after common fixture's imports and environment assertions;
        # all other operations run exactly the parallel-series fixture.
        swift_source = shard_fixture.SWIFT.replace("args = sys.argv[1:]", normal_swift + "\nargs = sys.argv[1:]", 1)
        script_path = Path(__file__).resolve().parent
        scenarios = ("complete", "missing-normal", "torn-normal", "missing-parallel", "different-inventory",
                     "rewritten-normal", "different-revision", "late-removal-parallel", "late-change-parallel")
        for mode in scenarios:
            with self.subTest(mode=mode), tempfile.TemporaryDirectory(prefix="mc-defaults-evidence-") as folder:
                root = Path(folder).resolve()
                scripts = root / "scripts"
                scripts.mkdir()
                for name in ("run-tests-only.sh", "test-parallel.sh"):
                    shutil.copy2(script_path / name, scripts)
                (scripts / "finish_test_defaults.py").write_text("pass\n")
                watchdog = scripts / "test-watchdog.sh"
                watchdog.write_text(shard_fixture.WATCHDOG.replace(
                    'print("watchdog: child-log-sha256 ',
                    'if Path(".build/mode").read_text() == "missing-parallel" and "--disable-xctest" in sys.argv:\n'
                    '    report.unlink()\n'
                    'if Path(".build/mode").read_text() == "rewritten-normal":\n'
                    '    normal = report.parent.parent.parent / "normal/normal.log" if "--disable-xctest" in sys.argv else None\n'
                    '    if normal is not None:\n'
                    '        normal.write_text(normal.read_text() + "extra log after verification\\n")\n'
                    'print("watchdog: child-log-sha256 '
                ))
                watchdog.chmod(0o755)
                (root / "Package.swift").write_text("// fixture\n")
                shutil.copy2(script_path.parent / ".gitignore", root)
                subprocess.run(["git", "init", "-q"], cwd=root, check=True)
                subprocess.run(["git", "add", "."], cwd=root, check=True)
                subprocess.run(["git", "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                                "-c", "commit.gpgSign=false", "commit", "-qm", "fixture"], cwd=root, check=True)

                binaries = root / ".build/bin"
                binaries.mkdir(parents=True)
                (binaries.parent / "mode").write_text(mode)
                if mode == "different-inventory":
                    (binaries.parent / "changed-census").touch()
                swift = binaries / "swift"
                swift.write_text(swift_source)
                swift.chmod(0o755)
                canonical = root / "logs/test-parallel"
                canonical.mkdir(parents=True)
                (canonical / "marker").write_text("keep")
                options = {"PATH": f"{binaries}:{os.environ['PATH']}", "SHARDS": "1",
                           "MYCODER_NATIVE_SERIES_ATTEMPT": "foreign/attempt-10", "PAR_IGNORE_LOCK": "1",
                           "SKIP_BUILD": "1", "WATCHDOG_SWEEP_ORPHANS": "1"}
                text = StringIO()
                execute_mode = guard.execute_mode

                def execute_and_alter(root, archive, script, args, env):
                    proof = execute_mode(root, archive, script, args, env)
                    if script == "scripts/test-parallel.sh" and mode.startswith("late-"):
                        xml, = (archive / "attempt-01/report").glob("chunk-*.xml")
                        if mode == "late-removal-parallel":
                            xml.unlink()
                        else:
                            xml.write_text(xml.read_text().replace('time="0.001"', 'time="0.002"'))
                    return proof

                with patch.dict(os.environ, options), contextlib.redirect_stdout(text), \
                        patch.object(guard, "execute_mode", side_effect=execute_and_alter), \
                        patch.object(guard, "preference_residues", return_value=set()), \
                        patch.object(guard.time, "sleep"), \
                        patch.object(guard.series_proof, "native_host", return_value={"synthetic": True}):
                    if mode == "complete":
                        guard.verify(root, root, guard.series_proof.command(
                            ["git", "rev-parse", "HEAD"], root, dict(os.environ)
                        ))
                    else:
                        with self.assertRaises((ValueError, guard.series_proof.Incomplete)):
                            guard.verify(root, root)
                receipt, = (root / "logs/test-parallel-series").glob("*/test-defaults-result.json")
                result = json.loads(receipt.read_text())
                self.assertEqual((canonical / "marker").read_text(), "keep")
                if mode == "complete":
                    self.assertEqual(result["status"], "passed")
                    self.assertEqual([proof["automatic_count"] for proof in result["runners"]], [2, 2])
                    self.assertEqual(text.getvalue().count("0 тестовых доменов"), 4)
                    self.assertEqual(result["preference_observations"], [
                        {"mode": "обычный", "before_count": 0, "after_counts": [0] * 5},
                        {"mode": "параллельный", "before_count": 0, "after_counts": [0] * 5},
                    ])
                    self.assertTrue((receipt.parent / "normal/normal-swift-testing.xml").is_file())
                    self.assertTrue((receipt.parent / "attempt-01/report/summary.txt").is_file())
                else:
                    self.assertEqual(result["status"], "incomplete")
                    self.assertTrue(result["reason"])
                    if mode in {"missing-normal", "torn-normal", "different-revision"}:
                        self.assertFalse((receipt.parent / "attempt-01").exists())
                    if mode.startswith("late-"):
                        self.assertEqual(len(result["runners"]), 2)
                        self.assertEqual(text.getvalue().count("0 тестовых доменов"), 4)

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

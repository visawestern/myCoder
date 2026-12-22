"""Portable checks of hosted-only gating, fixed discovery and xUnit receipts."""

from copy import deepcopy
from hashlib import sha256
import json
from pathlib import Path
import signal
import subprocess
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import MagicMock, patch
from xml.etree import ElementTree as ET

from run_hosted_mounted_qa import (
    HOSTED_CONTEXT, SUITES, VISUAL_GEOMETRY_SUITE, child_environment,
    hosted_geometry_metadata, hosted_identity, publish_receipt,
    run_suite, run_swift_process, terminate, verify_discovery, verify_suite,
)
from test_native_acceptance_report import report


class HostedMountedQATests(unittest.TestCase):
    revision = "a" * 40

    def identity(self, env, actual_home, *, system="Darwin", uid=501, euid=501):
        return hosted_identity(
            env, system=system, real_uid=uid, effective_uid=euid,
            login_lookup=lambda _: SimpleNamespace(pw_name="runner", pw_dir=str(actual_home)),
        )

    def test_current_real_host_identity(self):
        with tempfile.TemporaryDirectory() as directory:
            home = Path(directory).resolve()
            env = {**HOSTED_CONTEXT, "GITHUB_SHA": self.revision, "HOME": str(home)}
            self.assertEqual(self.identity(env, home), ("runner", home, self.revision))
            matching = {**env, "CFFIXED_USER_HOME": str(home)}
            self.assertEqual(self.identity(matching, home), ("runner", home, self.revision))

    def test_local_self_hosted_pull_request_non_main_and_root_never_opt_in(self):
        with tempfile.TemporaryDirectory() as directory:
            home = Path(directory)
            env = {**HOSTED_CONTEXT, "GITHUB_SHA": self.revision, "HOME": str(home)}
            controls = (
                ({"GITHUB_ACTIONS": ""}, {}), ({"GITHUB_EVENT_NAME": "pull_request"}, {}),
                ({"RUNNER_ENVIRONMENT": "self-hosted"}, {}), ({"GITHUB_REF": "refs/heads/feature"}, {}),
                ({"GITHUB_SHA": "main"}, {}), ({}, {"system": "Linux"}),
                ({}, {"uid": 0, "euid": 0}), ({}, {"euid": 502}),
            )
            for values, platform_args in controls:
                with self.subTest(values=values, platform=platform_args), self.assertRaises(ValueError):
                    self.identity({**env, **values}, home, **platform_args)

    def test_cosmetic_home_and_foundation_redirect_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            home = Path(directory) / "real"; home.mkdir()
            foreign = Path(directory) / "foreign"; foreign.mkdir()
            env = {**HOSTED_CONTEXT, "GITHUB_SHA": self.revision, "HOME": str(home)}
            for overrides in ({"HOME": str(foreign)}, {"HOME": "."},
                              {"CFFIXED_USER_HOME": str(foreign)}, {"CFFIXED_USER_HOME": ""}):
                with self.subTest(overrides=overrides), self.assertRaises(ValueError):
                    self.identity({**env, **overrides}, home)

    def test_child_environment_has_only_one_opt_in_and_no_inherited_secrets(self):
        host = {"HOME": "/Users/runner", "DEVELOPER_DIR": "/Xcode", "TMPDIR": "/wrong",
                "OPENAI_API_KEY": "fixture-secret", "GITHUB_TOKEN": "fixture-secret",
                "HTTPS_PROXY": "fixture-proxy", "MYCODER_QA_NATIVE_CHAT_SCROLL": "1",
                "MYCODER_QA_NATIVE_SIDEBAR_MENU": "1", "MYCODER_LIVE_TESTS": "1"}
        _, wanted, _ = SUITES[0]
        root = Path("/private/tmp/mycoder-mounted-fixture")
        work = root / "tmp"
        env = child_environment(host, "runner", Path(host["HOME"]), root, work, wanted)
        self.assertEqual({key for key in env if key.startswith("MYCODER_QA_NATIVE_")}, {wanted})
        self.assertFalse(set(host).intersection(env) - {"HOME", "DEVELOPER_DIR", "TMPDIR"})
        self.assertEqual(env["HOME"], host["HOME"])
        self.assertEqual(env["MYCODER_QA_ISOLATED_HOME"], host["HOME"])
        self.assertEqual(env["TMPDIR"], str(work) + "/")
        self.assertEqual(env["MYCODER_TEST_TMP"], str(work))
        self.assertEqual(env["MYCODER_DEFAULTS_MANIFEST"], str(work))
        self.assertEqual(env["GIT_ALLOW_PROTOCOL"], "file")

    def test_visual_scope_metadata_requires_exact_host_suite_and_revision(self):
        suite, opt_in, _ = VISUAL_GEOMETRY_SUITE
        full, full_opt_in, _ = SUITES[0]
        sidebar, sidebar_opt_in, _ = SUITES[1]
        env = {**HOSTED_CONTEXT, "GITHUB_SHA": self.revision, "SECRET": "not inherited"}
        metadata = hosted_geometry_metadata(env, self.revision, suite, opt_in)
        self.assertEqual(metadata, {**HOSTED_CONTEXT, "MYCODER_QA_HOSTED_GEOMETRY_REVISION": self.revision})
        controls = (
            (env, "b" * 40, suite, opt_in),
            ({**env, "RUNNER_ENVIRONMENT": "self-hosted"}, self.revision, suite, opt_in),
            ({**env, "GITHUB_EVENT_NAME": "pull_request"}, self.revision, suite, opt_in),
            ({**env, "GITHUB_REF": "refs/heads/other"}, self.revision, suite, opt_in),
            (env, self.revision, sidebar, sidebar_opt_in),
            (env, self.revision, full, full_opt_in),
            (env, self.revision, suite, sidebar_opt_in),
        )
        for candidate in controls:
            with self.subTest(candidate=candidate):
                self.assertEqual(hosted_geometry_metadata(*candidate), {})

    def test_original_mounted_report_cannot_count_as_visual_receipt_or_vice_versa(self):
        full, _, full_methods = SUITES[0]
        visual, _, visual_methods = VISUAL_GEOMETRY_SUITE
        full_id = f"myCoderTests.{full}/{full_methods[0]}"
        visual_id = f"myCoderTests.{visual}/{visual_methods[0]}"
        verify_discovery(full_id, full, full_methods)
        verify_discovery(visual_id, visual, visual_methods)
        with self.assertRaisesRegex(ValueError, "fixed test census differs"):
            verify_discovery(full_id, visual, visual_methods)
        with self.assertRaisesRegex(ValueError, "fixed test census differs"):
            verify_discovery(visual_id, full, full_methods)

        with tempfile.TemporaryDirectory() as directory:
            discovery = Path(directory) / "discovered.txt"
            xunit = Path(directory) / "focused.xml"
            for expected_suite, expected_methods, expected_id, wrong_id in (
                (full, full_methods, full_id, visual_id), (visual, visual_methods, visual_id, full_id)
            ):
                discovery.write_text(expected_id + "\n", encoding="utf-8")
                ET.ElementTree(report([wrong_id])).write(xunit, encoding="utf-8")
                with self.assertRaises(subprocess.CalledProcessError):
                    verify_suite(discovery, xunit, expected_suite, expected_methods, {})

    def test_fixed_discovery_cannot_shrink_expand_or_repeat_a_method(self):
        _, _, methods = SUITES[1]
        suite = SUITES[1][0]
        ids = [f"myCoderTests.{suite}/{method}" for method in methods]
        other = "myCoderTests.Other/unrelated()"
        verify_discovery("\n".join([ids[0] + "/Test File.swift:6:2", ids[1], other]), suite, methods)
        for failed in (ids[:1], [*ids, ids[0]], [*ids, f"myCoderTests.{suite}/extra()"], [other]):
            with self.subTest(failed=failed), self.assertRaisesRegex(ValueError, "fixed test census differs"):
                verify_discovery("\n".join(failed), suite, methods)

    def test_exact_xunit_failures_missing_extra_and_skip_do_not_count(self):
        suite, _, methods = SUITES[1]
        ids = [f"myCoderTests.{suite}/{method}" for method in methods]
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            discovery, xunit = root / "discovered.txt", root / "focused.xml"
            discovery.write_text("\n".join(ids), encoding="utf-8")
            good = report(ids)
            ET.ElementTree(good).write(xunit, encoding="utf-8")
            verify_suite(discovery, xunit, suite, methods, {})
            skipped = deepcopy(good)
            ET.SubElement(skipped[0][0], "skipped")
            skipped[0].set("skipped", "1")
            failed = deepcopy(good)
            ET.SubElement(failed[0][0], "failure")
            failed[0].set("failures", "1")
            for bad in (report(ids[:1]), report([*ids, "myCoderTests.Other/extra()"]), skipped, failed):
                ET.ElementTree(bad).write(xunit, encoding="utf-8")
                with self.assertRaises(subprocess.CalledProcessError):
                    verify_suite(discovery, xunit, suite, methods, {})
            xunit.unlink()
            with self.assertRaisesRegex(ValueError, "fresh xUnit result is missing"):
                verify_suite(discovery, xunit, suite, methods, {})

    def mock_suite(self, root, outcome):
        suite, opted, methods = SUITES[0]
        ids = [f"myCoderTests.{suite}/{method}" for method in methods]
        out = root / "suite"
        good_xml = ET.tostring(report(ids), encoding="utf-8")
        temporary_directory = tempfile.TemporaryDirectory

        def fake_swift(arguments, env, log, error_path=None):
            if "list" in arguments:
                log.write_text(ids[0] + "\n", encoding="utf-8")
                error_path.write_text("", encoding="utf-8")
                return
            xunit = Path(arguments[arguments.index("--xunit-output") + 1])
            xunit.write_bytes(good_xml)
            log.write_text("synthetic Swift log", encoding="utf-8")
            if outcome == "swift failure":
                raise subprocess.CalledProcessError(1, arguments)
            if outcome == "SIGTERM":
                terminate(signal.SIGTERM, None)

        def fake_cleanup(work, env, receipt_out):
            self.assertEqual(receipt_out, out)
            self.assertTrue(Path(env["TMPDIR"]).is_dir())
            self.assertFalse((out / "accepted.json").exists())
            if outcome == "cleanup failure":
                (out / "defaults-cleanup.log").write_text("synthetic cleanup failure", encoding="utf-8")
                raise subprocess.CalledProcessError(1, ["finish_test_defaults.py"])
            if outcome == "changed evidence":
                (out / "focused.xml").write_bytes(good_xml + b"\n")

        env = {"HOME": str(root)}
        with patch("run_hosted_mounted_qa.tempfile.TemporaryDirectory",
                   side_effect=lambda prefix, dir: temporary_directory(prefix=prefix, dir=root)), \
             patch("run_hosted_mounted_qa.run_swift", side_effect=fake_swift), \
             patch("run_hosted_mounted_qa.finish_defaults", side_effect=fake_cleanup):
            run_suite(out, env, "runner", root, self.revision, suite, opted, methods)

    def test_accepted_receipt_only_after_success_and_cleanup_with_exact_hashes(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self.mock_suite(root, "pass")
            out = root / "suite"
            suite, _, methods = SUITES[0]
            receipt = out / "accepted.json"
            self.assertEqual(json.loads(receipt.read_text()), {
                "schema": 1, "revision": self.revision, "suite": suite,
                "method_ids": [f"myCoderTests.{suite}/{method}" for method in methods],
                "sha256": {name: sha256((out / name).read_bytes()).hexdigest()
                           for name in ("discovered.txt", "focused.xml")},
            })
            original = receipt.read_bytes()
            with self.assertRaises(FileExistsError):
                publish_receipt(receipt, {"different": True})
            self.assertEqual(receipt.read_bytes(), original)
            self.assertEqual(list(out.glob(".accepted-*")), [])

    def test_green_xunit_nonzero_cleanup_or_interruption_never_has_accepted_receipt(self):
        controls = (
            ("swift failure", subprocess.CalledProcessError),
            ("cleanup failure", subprocess.CalledProcessError),
            ("changed evidence", ValueError),
            ("SIGTERM", KeyboardInterrupt),
        )
        for outcome, error in controls:
            with self.subTest(outcome=outcome), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                with self.assertRaises(error):
                    self.mock_suite(root, outcome)
                out = root / "suite"
                self.assertTrue((out / "focused.xml").is_file())
                self.assertTrue((out / "focused.log").is_file())
                self.assertFalse((out / "accepted.json").exists())
                if outcome == "cleanup failure":
                    self.assertTrue((out / "defaults-cleanup.log").is_file())

    def test_interrupted_swift_kills_and_joins_only_its_owned_group(self):
        process = MagicMock(pid=1234)
        process.__enter__.return_value = process
        process.wait.side_effect = [KeyboardInterrupt, -signal.SIGKILL]
        with patch("run_hosted_mounted_qa.subprocess.Popen", return_value=process) as launch, \
             patch("run_hosted_mounted_qa.os.killpg") as signal_group:
            with self.assertRaises(KeyboardInterrupt):
                run_swift_process(["test-fixture"], {}, None, None)
        self.assertTrue(launch.call_args.kwargs["start_new_session"])
        signal_group.assert_called_once_with(process.pid, signal.SIGKILL)
        self.assertEqual(process.wait.call_count, 2)

    def test_workflow_keeps_the_mounted_probe_optional_and_current_main_only(self):
        workflow = Path(__file__).resolve().parents[1] / ".github/workflows/ci.yml"
        text = workflow.read_text(encoding="utf-8")
        title = "      - name: Optional mounted UI evidence for the current hosted revision\n"
        mounted = text.split(title, 1)[1].split("\n      - name:", 1)[0]
        for required in ("github.event_name == 'push'", "github.ref == 'refs/heads/main'",
                         "matrix.sha == github.sha", "steps.test-build.outcome == 'success'",
                         "continue-on-error: true", "python3 -B scripts/run_hosted_mounted_qa.py"):
            self.assertIn(required, mounted)


if __name__ == "__main__":
    unittest.main()

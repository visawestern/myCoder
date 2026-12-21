"""Exercise the actual focused CI report gate without building on Linux."""
from pathlib import Path
import subprocess
import sys
import tempfile
from textwrap import dedent
import unittest
from xml.etree import ElementTree as ET


WORKFLOW = Path(__file__).resolve().parents[1] / ".github/workflows/ci.yml"
START = 'python3 - "$out/discovered.txt" "$out/focused.xml" "${suites[@]}" <<\'PY\'\n'
VERIFIER = dedent(WORKFLOW.read_text(encoding="utf-8").split(START, 1)[1].split("\n          PY\n", 1)[0])
FEED = "myCoderTests.Feed/updatesOnlyItsOwner(event:)"
WINDOW = "myCoderTests.Window/keyWindow()"
FOREIGN = "myCoderTests.Unrelated/other()"
SCHEDULE = (FEED, WINDOW)


def report(ids=SCHEDULE):
    root = ET.Element("testsuites")
    suite = ET.SubElement(root, "testsuite", name="TestResults", errors="0",
                          failures="0", skipped="0", tests=str(len(ids)))
    for test_id in ids:
        owner, name = test_id.rsplit("/", 1)
        ET.SubElement(suite, "testcase", classname=owner.replace("/", "."),
                      name=name, time="0.001")
    return root


class NativeAcceptanceReportTests(unittest.TestCase):
    def verify(self, xml, discovery=SCHEDULE, suites=("Feed", "Window")):
        with tempfile.TemporaryDirectory(prefix="mycoder-native-receipt-") as directory:
            root = Path(directory)
            listing = root / "discovered.txt"
            listing.write_text("\n".join(discovery) + "\n", encoding="utf-8")
            evidence = root / "focused.xml"
            ET.ElementTree(xml).write(evidence, encoding="utf-8")
            return subprocess.run(
                [sys.executable, "-B", "-c", VERIFIER, str(listing), str(evidence), *suites],
                capture_output=True, text=True, timeout=10,
            )

    def test_complete_exact_methods_accept_optional_source_metadata(self):
        fixture = [FEED + "/Test File.swift:4:2", WINDOW, FOREIGN]
        outcome = self.verify(report(), discovery=fixture)
        self.assertEqual(outcome.returncode, 0, outcome.stderr)
        self.assertIn("Feed: 1 discovered test", outcome.stdout)
        self.assertIn("Window: 1 discovered test", outcome.stdout)

    def test_empty_and_skipped_never_accept(self):
        empty = report(())
        skipped = report()
        skipped[0].set("tests", "1")
        skipped[0].set("skipped", "1")
        ET.SubElement(skipped[0][0], "skipped")
        for xml in (empty, skipped):
            self.assertNotEqual(self.verify(xml).returncode, 0)

    def test_foreign_duplicate_and_wrong_parameter_labels_do_not_count(self):
        for ids in ((FEED, WINDOW, FOREIGN), (FEED, WINDOW, WINDOW),
                    (FEED.replace("event:", "other:"), WINDOW)):
            with self.subTest(ids=ids):
                self.assertNotEqual(self.verify(report(ids)).returncode, 0)

    def test_missing_time_and_invalid_aggregate_do_not_accept(self):
        no_end = report()
        del no_end[0][0].attrib["time"]
        nan_time = report()
        nan_time[0][1].set("time", "NaN")
        wrong_total = report()
        wrong_total[0].set("tests", "3")
        for xml in (no_end, nan_time, wrong_total):
            self.assertNotEqual(self.verify(xml).returncode, 0)

    def test_nested_ids_are_kept_and_ambiguous_discovery_is_rejected(self):
        nested = "myCoderTests.Feed/Configured/Deep/updatesOnlyItsOwner(event:)"
        fixture = (nested, WINDOW)
        self.assertEqual(self.verify(report(fixture), discovery=fixture).returncode, 0)
        malformed = report(fixture)
        malformed[0][0].set("classname", "myCoderTests.Feed.Configured/Deep")
        self.assertNotEqual(self.verify(malformed, discovery=fixture).returncode, 0)
        ambiguous = (*SCHEDULE, FEED + "/Other.swift:8:2")
        self.assertNotEqual(self.verify(report(), discovery=ambiguous).returncode, 0)


if __name__ == "__main__":
    unittest.main()

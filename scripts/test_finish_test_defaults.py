import os
import subprocess
import sys
import plistlib
import tempfile
import unittest
from pathlib import Path
from uuid import uuid4

from finish_test_defaults import describe_failures, finish


class CleanupTests(unittest.TestCase):
    def test_manual_fallback_only_deletes_empty_uuid_plists(self):
        with tempfile.TemporaryDirectory() as home:
            prefs = Path(home) / 'Library/Preferences'
            prefs.mkdir(parents=True)
            script = Path(__file__).with_name('finish_test_defaults.py')
            domain = f'com.mycoder.tests.manual.{str(uuid4()).upper()}'
            for name, value, remove in [(domain, {}, True), (domain, {'key': 1}, False),
                                        ('com.mycoder.tests.unknown', {}, False)]:
                file = prefs / (name + '.plist')
                file.write_bytes(plistlib.dumps(value))
                result = subprocess.run([sys.executable, str(script), '--empty-only', name],
                                        env={**os.environ, 'HOME': home})
                self.assertEqual(result.returncode == 0, remove)
                self.assertEqual(file.exists(), not remove)


    def test_only_registered_empty_test_domains_are_removed(self):
        with tempfile.TemporaryDirectory() as tmp:
            markers = Path(tmp) / 'markers'
            markers.mkdir()
            def domain(label):
                return f'com.mycoder.tests.{label}.{str(uuid4()).upper()}'

            empty, data, link, unrelated = map(domain, ('empty', 'data', 'link', 'other'))
            invalid = 'com.mycoder.tests.production'
            for name in (empty, data, link, invalid):
                (markers / name).touch()
            def path(name):
                return Path(tmp) / (name + '.plist')

            for name in (empty, invalid, unrelated):
                path(name).write_bytes(plistlib.dumps({}))
            path(data).write_bytes(plistlib.dumps({'value': True}))
            path(link).symlink_to(path(unrelated))
            self.assertCountEqual(finish(markers, Path(tmp)), [data, link])
            self.assertFalse(path(empty).exists())
            for name in (data, link, unrelated, invalid):
                self.assertTrue(path(name).exists())

    def test_failure_diagnostics_name_fixtures_without_values_or_uuid(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            markers = root / "markers"
            markers.mkdir()
            contents = ("nonempty", "nonempty", "malformed", "not-regular-file", "symlink")
            ids = {}
            for reason in contents:
                suffix = str(uuid4()).upper()
                domain = "com.mycoder.tests." + reason + "." + suffix
                (markers / domain).touch()
                ids[domain] = reason
                path = root / (domain + ".plist")
                if reason == "nonempty":
                    path.write_bytes(plistlib.dumps({"fictional": "NeverPrintThisValue"}))
                elif reason == "malformed":
                    path.write_bytes(b"<plist><dict>")
                elif reason == "not-regular-file":
                    path.mkdir()
                else:
                    path.symlink_to(root / "nonexistent-unrelated")
            diagnostics = {}
            self.assertCountEqual(finish(markers, root, diagnostics), ids.keys())
            self.assertEqual(diagnostics, ids)
            summary = describe_failures(diagnostics)
            self.assertIn("nonempty (nonempty: 2)", summary)
            self.assertIn("malformed (malformed: 1)", summary)
            self.assertNotIn("NeverPrintThisValue", summary)
            self.assertNotIn(str(root), summary)
            for domain in ids:
                self.assertNotIn(domain.rsplit(".", 1)[1], summary)
                self.assertTrue(os.path.lexists(root / (domain + ".plist")))

    def test_malformed_registered_plist_is_reported_without_stopping_cleanup(self):
        malformed_plists = (
            b'<?xml version="1.0"?><plist><dict>',
            b'<plist><integer>not-an-integer</integer></plist>',
            b'<plist><date>not-a-date</date></plist>',
        )
        for malformed in malformed_plists:
            with self.subTest(contents=malformed), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                markers = root / 'markers'
                preferences = root / 'preferences'
                markers.mkdir()
                preferences.mkdir()
                damaged = f'com.mycoder.tests.damaged.{str(uuid4()).upper()}'
                empty = f'com.mycoder.tests.empty.{str(uuid4()).upper()}'
                for name in (damaged, empty):
                    (markers / name).touch()
                damaged_path = preferences / (damaged + '.plist')
                empty_path = preferences / (empty + '.plist')
                damaged_path.write_bytes(malformed)
                empty_path.write_bytes(plistlib.dumps({}))

                self.assertEqual(finish(markers, preferences), [damaged])
                self.assertEqual(damaged_path.read_bytes(), malformed)
                self.assertFalse(empty_path.exists())

                # Simulate the writer replacing a malformed snapshot before retry.
                damaged_path.write_bytes(plistlib.dumps({}))
                self.assertEqual(finish(markers, preferences), [])
                self.assertFalse(damaged_path.exists())

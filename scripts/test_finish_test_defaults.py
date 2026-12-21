import plistlib
import tempfile
import unittest
from pathlib import Path
from uuid import uuid4

from finish_test_defaults import finish


class CleanupTests(unittest.TestCase):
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

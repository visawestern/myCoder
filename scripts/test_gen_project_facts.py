import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import gen_project_facts as facts


class ProjectFactsTestFilesTests(unittest.TestCase):
    def test_ignore_external_test_directories_and_build_outputs(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary) / "OuterTests" / "myCoder"
            paths = [
                "myCoder/ServicesTests/Nested/Real.swift",
                "myCoder/Subarea/CoreTests/Second.swift",
                "myCoder/Sources/Regular.swift",
                ".build/checkouts/Dependency/Tests/Dependency.swift",
                "myCoder/CoreTests/.build/checkouts/OtherTests/NestedBuild.swift",
                "ExternalTests/External.swift",
            ]
            for name in paths:
                path = root / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text("@Test", encoding="utf-8")

            with patch.object(facts, "ROOT", root):
                files = {path.relative_to(root).as_posix() for path in facts.test_files()}

            self.assertEqual(files, set(paths[:2]))


if __name__ == "__main__":
    unittest.main()

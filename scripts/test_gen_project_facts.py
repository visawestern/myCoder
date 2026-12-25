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



class ProjectFactsDefaultPackageTests(unittest.TestCase):
    def test_opt_in_targets_do_not_change_default_package_facts(self):
        manifest = """// swift-tools-version: 6.0
        let swift6OptInSettings: [SwiftSetting] = [.swiftLanguageMode(.v6)]
        let package = Package(
            name: "Example )",
            platforms: [.macOS("26.0")],
            targets: [
                .target(name: "Base", path: "Sources/Base", swiftSettings: swift6OptInSettings),
                .testTarget(name: "BaseTests", dependencies: ["Base"]),
            ],
            swiftLanguageModes: [.v5]
        )
        if Context.environment["QA"] == "1" {
            package.targets.append(.executableTarget(
                name: "OptionalQA", dependencies: ["Base"], swiftSettings: swift6OptInSettings
            ))
            package.targets.append(.testTarget(name: "OptionalTests", dependencies: ["Base"]))
        }
        """
        graph = facts.package_facts(manifest)
        self.assertEqual(graph["modules"], ["Base", "BaseTests"])
        self.assertEqual(graph["automaticTestTargets"], ["BaseTests"])
        self.assertEqual(graph["strictConcurrencyTargets"], ["Base"])
        self.assertEqual(graph["targetGraph"], [
            {"name": "Base", "kind": "target", "path": "Sources/Base", "dependencies": []},
            {"name": "BaseTests", "kind": "testTarget", "path": "Tests/BaseTests",
             "dependencies": ["Base"]},
        ])

if __name__ == "__main__":
    unittest.main()

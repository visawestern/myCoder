#!/usr/bin/env python3
"""CLI regressions for the prompt-measurement gate with a deterministic encoder."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


SCRIPT = Path(__file__).with_name("measure_prompt_tokens.py")
FAKE_TIKTOKEN = """class Encoder:
    def encode(self, text):
        return text.split()

def get_encoding(_):
    return Encoder()
"""


class PromptMeasurementCLITests(unittest.TestCase):
    def measure(self, files):
        with tempfile.TemporaryDirectory(prefix="mycoder-prompt-measure-") as directory:
            root = Path(directory)
            prompts = root / "prompts"
            prompts.mkdir()
            (root / "tiktoken.py").write_text(FAKE_TIKTOKEN, encoding="utf-8")
            for filename, text in files.items():
                (prompts / filename).write_text(text, encoding="utf-8")
            env = {
                **os.environ,
                "PYTHONPATH": str(root),
                "PYTHONDONTWRITEBYTECODE": "1",
                "PYTHONNOUSERSITE": "1",
            }
            return subprocess.run(
                [sys.executable, "-B", str(SCRIPT), str(prompts)],
                capture_output=True, text=True, env=env, timeout=10,
            )

    def test_report_only_pairs_cannot_substitute_for_direct(self):
        result = self.measure({"acp-test-small.txt": "a b", "acp-test-full.txt": "a"})
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn("Direct", result.stderr)

    def test_empty_or_whitespace_only_prompt_is_invalid(self):
        for side, value in (("small", ""), ("small", " \n\t"), ("full", " ")):
            with self.subTest(side=side, value=value):
                files = {"openai-test-small.txt": "a", "openai-test-full.txt": "a b c"}
                files[f"openai-test-{side}.txt"] = value
                result = self.measure(files)
                self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
                self.assertIn(f"openai-test-{side}.txt", result.stderr)
                self.assertNotIn("inf", result.stdout)

    def test_orphaned_small_or_full_input_is_invalid(self):
        for missing_side in ("full", "small"):
            with self.subTest(missing_side=missing_side):
                existing = "small" if missing_side == "full" else "full"
                result = self.measure({
                    "openai-test-small.txt": "a", "openai-test-full.txt": "a b c",
                    f"openai-other-{existing}.txt": "unpaired",
                })
                self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
                self.assertIn(f"openai-other-{missing_side}.txt", result.stderr)

    def test_insufficient_direct_reduction_fails(self):
        result = self.measure({"openai-test-small.txt": "a b", "openai-test-full.txt": "a b c d"})
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("ratio=2.00", result.stdout)

    def test_exact_direct_threshold_and_valid_report_only_pair(self):
        result = self.measure({
            "openai-test-small.txt": "a b", "openai-test-full.txt": "a b c d e f",
            "acp-test-small.txt": "a b", "acp-test-full.txt": "a",
        })
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("ratio=3.00 ok", result.stdout)
        self.assertIn("ratio=0.50 для отчёта", result.stdout)


if __name__ == "__main__":
    unittest.main()

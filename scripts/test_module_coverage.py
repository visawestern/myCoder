"""Independent synthetic JSON/LCOV fixture regressions for module_coverage."""
from copy import deepcopy
from fractions import Fraction
import hashlib
import json
import tempfile
from pathlib import Path
import unittest

import module_coverage as cov


CORE = "myCoder/Sources/Core/A.swift"
CORE2 = "myCoder/Sources/Core/B.swift"
SERV = "myCoder/Sources/ServicesLayer/C.swift"


def blob(data):
    return hashlib.sha1(b"blob " + str(len(data)).encode() + b"\0" + data).hexdigest()


def segments(hits):
    entries = []
    for line, count in sorted(hits.items()):
        entries.extend([[line, 1, count, True, True, False],
                        [line, 5, 0, False, False, False]])
    return entries


def record(root, path, hits, branches=(), *, overcount=0):
    return {
        "filename": str(root / path), "segments": segments(hits), "branches": list(branches),
        "summary": {
            "lines": {"count": len(hits) + overcount, "covered": sum(n > 0 for n in hits.values())},
            "branches": {"count": 2 * len(branches), "covered": sum(x[4] > 0 for x in branches) + sum(x[5] > 0 for x in branches)},
        },
    }


def report(*records):
    return {"type": "llvm.coverage.json.export", "version": "2.0.1", "data": [{"files": list(records)}]}


def trace(root, path, hits, overcount=0):
    rows = [f"SF:{root / path}", *(f"DA:{line},{count}" for line, count in sorted(hits.items())),
            f"LF:{len(hits) + overcount}", f"LH:{sum(n > 0 for n in hits.values())}", "end_of_record"]
    return "\n".join(rows) + "\n"


class ExactCoverageTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name).resolve()
        self.data = b"abcde\nfghij\nklmno\n"
        self.inventory = {}
        for path in (CORE, CORE2, SERV):
            dest = self.root / path
            dest.parent.mkdir(parents=True, exist_ok=True)
            dest.write_bytes(self.data)
            self.inventory[path] = blob(self.data)

    def test_full_source_snapshot_refuses_extra_and_missing_source(self):
        expected = cov.snapshot_digest(self.root, self.inventory)
        self.assertEqual(expected, cov.snapshot_digest(self.root, dict(reversed(list(self.inventory.items())))))
        extra = self.root / "myCoder/Sources/Core/Unexpected.swift"
        extra.write_bytes(self.data)
        with self.assertRaisesRegex(ValueError, "source set differs"):
            cov.snapshot_digest(self.root, self.inventory)
        extra.unlink()
        (self.root / CORE2).unlink()
        with self.assertRaisesRegex(ValueError, "source set differs"):
            cov.snapshot_digest(self.root, self.inventory)

    def test_complete_inputs_refuse_reduced_manifest_tests_and_extra_file(self):
        tree = dict(self.inventory)
        package = self.root / "Package.swift"
        package.write_bytes(b"full manifest")
        tree["Package.swift"] = blob(b"full manifest")
        test = self.root / "myCoder/CoreTests/Original.swift"
        test.parent.mkdir(parents=True)
        test.write_bytes(b"original test")
        tree["myCoder/CoreTests/Original.swift"] = blob(b"original test")
        full = cov.complete_snapshot_digest(self.root, tree)
        cache = self.root / ".build"
        cache.mkdir()
        (cache / "artifact").write_bytes(b"build")
        self.assertEqual(cov.complete_snapshot_digest(self.root, tree), full)
        package.write_bytes(b"focused manifest")
        with self.assertRaisesRegex(ValueError, "tracked input bytes differ"):
            cov.complete_snapshot_digest(self.root, tree)
        package.write_bytes(b"full manifest")
        test.unlink()
        with self.assertRaisesRegex(ValueError, "complete tracked input set differs"):
            cov.complete_snapshot_digest(self.root, tree)
        test.write_bytes(b"original test")
        (test.parent / "Different.swift").write_bytes(b"unexpected")
        with self.assertRaisesRegex(ValueError, "complete tracked input set differs"):
            cov.complete_snapshot_digest(self.root, tree)

    def test_canonical_full_target_inventory_cannot_shrink(self):
        tree = {"Package.swift": cov.REVIEWED_PACKAGE_BLOB}
        core = cov.required_test_targets(tree, {"MyCoderCore"})
        self.assertEqual(len(core), 8)
        self.assertIn("MyCoderServicesExecutionTests", core)
        self.assertIn("myCoderTests", core)
        self.assertEqual(cov.required_test_targets(tree, {"MyCoderLint"}), ["MyCoderLintTests"])
        with self.assertRaisesRegex(ValueError, "reviewed full test target graph"):
            cov.required_test_targets({"Package.swift": "focused"}, {"MyCoderCore"})

    def test_exact_full_run_receipt_rejects_filtered_wrong_artifact_and_empty_run(self):
        snapshot = cov.snapshot_digest(self.root, self.inventory)
        tracked_snapshot = cov.complete_snapshot_digest(self.root, self.inventory)
        commit = "a" * 40
        artifact = {"root": str(self.root), "binarySHA256": "b" * 64, "profileSHA256": "c" * 64}
        log = self.root / "test.log"
        log.write_text("✔ Test run with 24 tests in 8 suites passed after 1.2 seconds.\n")
        receipt = self.root / "receipt.json"
        value = {"targetCommit": commit, "sourceRoot": str(self.root),
                 "sourceSnapshotBefore": snapshot, "sourceSnapshotAfter": snapshot,
                 "trackedSnapshotBefore": tracked_snapshot, "trackedSnapshotAfter": tracked_snapshot,
                 "testTarget": "MyCoderCoreTests", "command": ["./scripts/test-module.sh",
                     "MyCoderCoreTests", "--enable-code-coverage", "--jobs", "8", "--no-parallel"],
                 "exitCode": 0, "testLog": str(log), "testLogSHA256": cov.sha256_file(log),
                 "binarySHA256": artifact["binarySHA256"], "profileSHA256": artifact["profileSHA256"]}
        receipt.write_text(json.dumps(value))
        self.assertEqual(cov.validate_test_receipt(receipt, commit, snapshot, tracked_snapshot, artifact)["target"], "MyCoderCoreTests")
        for field, bad in (("sourceSnapshotBefore", "wrong"), ("trackedSnapshotAfter", "focused"), ("exitCode", 1),
                           ("command", value["command"] + ["--filter", "Examples"]),
                           ("binarySHA256", "other"), ("testLogSHA256", "wrong")):
            with self.subTest(field=field), self.assertRaises(ValueError):
                receipt.write_text(json.dumps({**value, field: bad}))
                cov.validate_test_receipt(receipt, commit, snapshot, tracked_snapshot, artifact)
        log.write_text("✔ Test run with 0 tests in 0 suites passed after 1.2 seconds.\n")
        receipt.write_text(json.dumps({**value, "testLogSHA256": cov.sha256_file(log)}))
        with self.assertRaisesRegex(ValueError, "no successful nonempty"):
            cov.validate_test_receipt(receipt, commit, snapshot, tracked_snapshot, artifact)

    def test_line_union_and_separate_module_denominators(self):
        a = record(self.root, CORE, {1: 4, 2: 0}, overcount=1)
        b = record(self.root, CORE, {1: 0, 2: 7})
        c = record(self.root, CORE2, {2: 0, 3: 0})
        d = record(self.root, SERV, {1: 3})
        first, _ = cov.read_pair(report(a, c, d),
            trace(self.root, CORE, {1: 4, 2: 0}, overcount=1) + trace(self.root, CORE2, {2: 0, 3: 0})
            + trace(self.root, SERV, {1: 3}), self.root, self.inventory)
        second, _ = cov.read_pair(report(b), trace(self.root, CORE, {1: 0, 2: 7}), self.root, self.inventory)
        cov.union_bits(first[CORE], second[CORE])
        result = cov.aggregate(self.inventory, {"MyCoderCore", "MyCoderServices"},
                               {CORE: {2, 3}, SERV: {1, 3}}, first, {}, Fraction(95), set())
        self.assertEqual(result["MyCoderCore"]["allLines"], {"hit": 2, "executable": 4, "percent": 50.0, "status": "fail"})
        self.assertEqual(result["MyCoderCore"]["changedLines"], {"hit": 1, "executable": 1, "percent": 100.0, "status": "pass"})
        self.assertEqual(result["MyCoderServices"]["allLines"]["executable"], 1)
        self.assertEqual(result["MyCoderServices"]["allLines"]["status"], "pass")

    def test_repeated_export_records_union_hits_not_denominator(self):
        a = record(self.root, CORE, {1: 0, 2: 2})
        b = record(self.root, CORE, {1: 7, 2: 0})
        doc = report(a)
        doc["data"].append({"files":[b]})
        mapped, _ = cov.read_pair(doc, trace(self.root, CORE, {1: 0, 2: 2}) + trace(self.root, CORE, {1: 7, 2: 0}),
                                  self.root, self.inventory)
        self.assertEqual(mapped[CORE], {1: True, 2: True})

    def test_missing_module_or_changed_source_is_incomplete_not_100(self):
        result = cov.aggregate(self.inventory, {"MyCoderCore", "MyCoderServices"},
                               {CORE2: {1}, SERV: {1}}, {CORE: {1: True}}, {}, Fraction(95), set())
        core = result["MyCoderCore"]
        self.assertEqual(core["allLines"]["status"], "incomplete")
        self.assertEqual(core["filesWithoutCoverageRecord"], [CORE2])
        self.assertEqual(core["changedLines"]["status"], "incomplete")
        self.assertEqual(result["MyCoderServices"]["allLines"]["percent"], None)
        self.assertEqual(result["MyCoderServices"]["changedLines"]["status"], "incomplete")

    def test_explicit_zero_exec_is_not_applicable(self):
        doc = report(record(self.root, CORE, {}), record(self.root, CORE2, {}))
        mapped, _ = cov.read_pair(doc, trace(self.root, CORE, {}), self.root, self.inventory)
        result = cov.aggregate(self.inventory, {"MyCoderCore"}, {CORE: {1}}, mapped, {}, Fraction(95), set())
        self.assertEqual(result["MyCoderCore"]["allLines"]["status"], "not_applicable")
        self.assertIsNone(result["MyCoderCore"]["changedLines"]["percent"])

    def test_native_lcov_disagreement_refuses_json_estimate(self):
        doc = report(record(self.root, CORE, {1: 4, 2: 0}))
        for wrong in ({1: 0, 2: 0}, {1: 4}, {1: 4, 3: 0}):
            with self.subTest(wrong=wrong), self.assertRaisesRegex(ValueError, "line maps differ"):
                cov.read_pair(doc, trace(self.root, CORE, wrong), self.root, self.inventory)

    def test_changed_source_or_foreign_project_refused(self):
        doc = report(record(self.root, CORE, {1: 4}))
        (self.root / CORE).write_text("different")
        with self.assertRaisesRegex(ValueError, "source bytes differ"):
            cov.read_pair(doc, trace(self.root, CORE, {1: 4}), self.root, self.inventory)
        doc["data"][0]["files"][0]["filename"] = "/foreign/" + CORE
        with self.assertRaisesRegex(ValueError, "foreign project source"):
            cov.read_pair(doc, "", self.root, self.inventory)

    def test_mapped_overlapping_line_and_skipped_segment(self):
        data = [
            [1, 1, 3, True, True, False],  # carries into next line
            [3, 1, 0, False, True, False],  # skip masks carried count
            [4, 1, 0, True, True, False],
            [4, 5, 0, False, False, False],
        ]
        self.assertEqual(cov.segment_hits(data, 4), {1: True, 2: True, 4: False})
        with self.assertRaisesRegex(ValueError, "unordered"):
            cov.segment_hits(list(reversed(data)), 4)
        with self.assertRaisesRegex(ValueError, "unsupported"):
            cov.segment_hits([[1, 1, 1, True]], 4)

    def test_branch_union_and_ambiguous_or_unavailable(self):
        yes = [1, 1, 1, 4, 3, 0, 0, 0, 4]
        no = [1, 1, 1, 4, 0, 7, 0, 0, 4]
        first = cov.branch_map(record(self.root, CORE, {1: 1}, [yes]), 3)
        second = cov.branch_map(record(self.root, CORE, {1: 1}, [no]), 3)
        joined = cov.join_branches(first, second)
        self.assertEqual(cov.changed_branches(CORE, {CORE: joined}, {1}, True)["status"], "pass")
        self.assertEqual(cov.changed_branches(CORE, {CORE: first}, {1}, True)["hit"], 1)
        self.assertEqual(cov.changed_branches(CORE, {CORE: {}}, {1}, True)["status"], "unavailable_or_no_branch_records")
        self.assertEqual(cov.changed_branches(CORE, {CORE: None}, {1}, True)["status"], "unavailable")
        self.assertIsNone(cov.branch_map(record(self.root, CORE, {1: 1}, [yes, no]), 3))
        self.assertIsNone(cov.join_branches(first, {}))
        self.assertEqual(cov.changed_branches(CORE, {CORE: first}, {3}, True)["status"], "not_applicable")

    def test_explicit_paired_zero_branch_outcomes_require_both_exports(self):
        r = record(self.root, CORE, {1: 1})
        doc = report(r)
        def paired(native):
            return cov.read_pair(doc, native, self.root, self.inventory)[1][CORE]
        raw = trace(self.root, CORE, {1: 1})
        zero = raw.replace("end_of_record", "BRF:0\nBRH:0\nend_of_record")
        self.assertEqual(paired(zero), {})
        for bad in (
            raw,  # missing independent branch witness
            zero.replace("BRH:0", "BRH:1"),
            zero.replace("BRF:0", "BRF:1"),
            zero.replace("BRF:0", "BRF:0\nBRF:0"),
            zero.replace("BRF:0", "BRDA:1,0,0,0\nBRF:0"),
            zero.replace("BRF:0", "BRDA:bogus\nBRF:0"),
            zero + raw,  # duplicate file with no branch evidence
            zero + zero.replace("BRH:0", "BRH:1"),
        ):
            with self.subTest(native=bad):
                self.assertIsNone(paired(bad))
        missing = deepcopy(doc)
        del missing["data"][0]["files"][0]["branches"]
        self.assertIsNone(cov.read_pair(missing, zero, self.root, self.inventory)[1][CORE])
        self.assertEqual(cov.read_pair(doc, zero + zero, self.root, self.inventory)[1][CORE], {})

    def test_malformed_branch_prefix_cannot_certify_zero(self):
        doc = report(record(self.root, CORE, {1: 1}))
        raw = trace(self.root, CORE, {1: 1})
        zero = raw.replace("end_of_record", "BRF:0\nBRH:0\nend_of_record")
        self.assertEqual(cov.read_pair(doc, zero, self.root, self.inventory)[1][CORE], {})
        for malformed in ("BRDA", "BRFfoo", "BRH", " BRDA:1,0,0,1", "\tBRF:0"):
            with self.subTest(malformed=malformed):
                native = zero.replace("end_of_record", malformed + "\nend_of_record")
                lines, branches = cov.read_pair(doc, native, self.root, self.inventory)
                self.assertEqual(lines[CORE], {1: True})
                self.assertIsNone(branches[CORE])
                metric = cov.changed_branches(CORE, branches, {1}, True)
                self.assertEqual(metric["status"], "unavailable")
                self.assertIsNone(metric["percent"])

    def test_measured_branch_totals_and_duplicate_native_union_stay_exact(self):
        yes = [1, 1, 1, 4, 3, 0, 0, 0, 4]
        no = [1, 1, 1, 4, 0, 7, 0, 0, 4]
        raw = trace(self.root, CORE, {1: 1})
        first = raw.replace("end_of_record", "BRDA:1,0,0,3\nBRDA:1,0,1,-\nBRF:2\nBRH:1\nend_of_record")
        second = raw.replace("end_of_record", "BRDA:1,0,0,0\nBRDA:1,0,1,7\nBRF:2\nBRH:1\nend_of_record")
        a, b = record(self.root, CORE, {1: 1}, [yes]), record(self.root, CORE, {1: 1}, [no])
        _, partial = cov.read_pair(report(a), first, self.root, self.inventory)
        self.assertEqual(cov.changed_branches(CORE, partial, {1}, True)["status"], "fail")
        doc = report(a)
        doc["data"].append({"files": [b]})
        _, joined = cov.read_pair(doc, first + second, self.root, self.inventory)
        self.assertEqual(cov.changed_branches(CORE, joined, {1}, True)["status"], "pass")
        for bad in (raw, first.replace("BRH:1", "BRH:0"),
                    first.replace("BRDA:1,0,1,-", "BRDA:1,0,0,0"),
                    first.replace("BRDA:1", "BRDA:2"),  # equal totals, wrong source line
                    first.replace("BRDA:1,0,1,-", "BRDA:1,0,1,8").replace("BRH:1", "BRH:2")):
            with self.subTest(native=bad):
                self.assertIsNone(cov.read_pair(report(a), bad, self.root, self.inventory)[1][CORE])

    def test_conditional_branch_gate_never_waives_lines_receipts_or_measured_outcomes(self):
        yes = [1, 1, 1, 4, 3, 0, 0, 0, 4]
        no = [1, 1, 1, 4, 0, 7, 0, 0, 4]
        measured = cov.join_branches(cov.branch_map(record(self.root, CORE2, {1: 1}, [yes]), 3),
                                     cov.branch_map(record(self.root, CORE2, {1: 1}, [no]), 3))
        partial = cov.branch_map(record(self.root, CORE2, {1: 1}, [yes]), 3)
        paths = {CORE, CORE2}
        complete_lines = {CORE: {1: True}, CORE2: {1: True}}
        change = {CORE: {1}, CORE2: {1}}
        def aggregate(records, lines=complete_lines):
            return cov.aggregate(self.inventory, {"MyCoderCore"}, change, lines, records, Fraction(95), paths)
        metrics = aggregate({CORE: {}, CORE2: measured})
        item = metrics["MyCoderCore"]["changedBranches"][CORE]
        self.assertEqual(item["status"], "unavailable_or_no_branch_records")
        self.assertIsNone(item["hit"])
        self.assertIsNone(item["executable"])
        self.assertIsNone(item["percent"])
        self.assertEqual(cov.acceptance_result(metrics, True, True), 0)
        self.assertEqual(cov.branch_availability(metrics)["noMetricPairedZeroPaths"], [CORE])
        self.assertEqual(cov.branch_availability(metrics)["measuredChangedOutcomePaths"], [CORE2])
        self.assertEqual(cov.acceptance_result(metrics, False, True), 2)
        self.assertEqual(cov.acceptance_result(metrics, True, False), 2)
        self.assertEqual(cov.acceptance_result(aggregate({CORE: {}, CORE2: partial}), True, True), 1)
        self.assertEqual(cov.acceptance_result(aggregate({CORE: None, CORE2: measured}), True, True), 2)
        missing = {CORE: {1: True}}
        self.assertEqual(cov.acceptance_result(aggregate({CORE: {}, CORE2: measured}, missing), True, True), 2)
        uncovered = {CORE: {1: False}, CORE2: {1: True}}
        self.assertEqual(cov.acceptance_result(aggregate({CORE: {}, CORE2: measured}, uncovered), True, True), 1)

    def test_invalid_json_and_incomplete_lcov(self):
        doc = report(record(self.root, CORE, {1: 1}))
        bad = deepcopy(doc)
        del bad["data"][0]["files"][0]["segments"]
        with self.assertRaisesRegex(ValueError, "missing detailed JSON"):
            cov.read_pair(bad, "", self.root, self.inventory)
        with self.assertRaisesRegex(ValueError, "unfinished LCOV"):
            cov.read_pair(doc, f"SF:{self.root / CORE}\nDA:1,1\n", self.root, self.inventory)


if __name__ == "__main__":
    unittest.main()

#!/usr/bin/env python3
"""Exact production-module and changed-line coverage using paired LLVM exports.

The caller supplies its already tested binary/profile pairs (no builds here).
Every artifact is exported twice by the same LLVM tool, from the same pinned
binary/profile. The JSON segment line map must agree with its LCOV DA line map.
Across independent artifacts, union physical source lines and OR hits; never
average percentages or add duplicate denominators. Output is JSON.

Before each full scoped test run, use --snapshot-only with the pinned Git
--root and --target plus its actual --source-root; repeat after the test.
The external runner saves both production and complete tracked-tree snapshot SHA-256 values and its exact command,
exit code, stdout/stderr test log hash and test-produced binary/profile hashes
in one receipt JSON per artifact. See validate_test_receipt for field names.
Without those witnesses the tool reports exploratory metrics but cannot
certify final acceptance. It never builds, writes or invents a test receipt.
"""
import argparse
from collections import Counter, defaultdict
from fractions import Fraction
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys

from diff_coverage import changed_lines, summary_can_overcount


MODULE_ROOTS = {
    "MyCoderCore": "myCoder/Sources/Core/",
    "MyCoderStorage": "myCoder/Sources/Storage/",
    "MyCoderServicesLogging": "myCoder/Sources/ServicesLogging/",
    "MyCoderServicesExecution": "myCoder/Sources/ServicesExecution/",
    "MyCoderServices": "myCoder/Sources/ServicesLayer/",
    "MyCoderUI": "myCoder/Sources/UILayer/",
    "myCoder": "myCoder/Sources/AppEntry/",
    "MyCoderLint": "myCoder/Lint/",
}


# Exact independently reviewed SwiftPM graph. A changed manifest must be
# re-reviewed, rather than silently accepting a reduced scope as full tests.
REVIEWED_PACKAGE_BLOB = "48b449a06cd3f009b77a56a1716336e418748834"
TEST_TARGET_MODULES = {
    "MyCoderCoreTests": {"MyCoderCore"},
    "MyCoderStorageTests": {"MyCoderCore", "MyCoderStorage"},
    "MyCoderServicesLoggingTests": {"MyCoderCore", "MyCoderStorage", "MyCoderServicesLogging"},
    "MyCoderServicesExecutionTests": {"MyCoderCore", "MyCoderStorage", "MyCoderServicesExecution"},
    "MyCoderPassiveServicesTests": {"MyCoderCore", "MyCoderStorage", "MyCoderServices",
                                    "MyCoderServicesLogging", "MyCoderServicesExecution"},
    "MyCoderServicesTests": {"MyCoderCore", "MyCoderStorage", "MyCoderServices",
                             "MyCoderServicesLogging", "MyCoderServicesExecution"},
    "MyCoderPassiveUITests": {"MyCoderCore", "MyCoderStorage", "MyCoderServices", "MyCoderUI",
                              "MyCoderServicesLogging", "MyCoderServicesExecution"},
    "myCoderTests": {"MyCoderCore", "MyCoderStorage", "MyCoderServices", "MyCoderUI", "myCoder",
                     "MyCoderServicesLogging", "MyCoderServicesExecution"},
    "MyCoderLintTests": {"MyCoderLint"},
}


def required_test_targets(tree, modules):
    require(tree.get("Package.swift") == REVIEWED_PACKAGE_BLOB,
            "Package.swift differs from independently reviewed full test target graph")
    return sorted(t for t, links in TEST_TARGET_MODULES.items() if modules & links)


def module_for(path):
    return next((name for name, prefix in MODULE_ROOTS.items()
                 if path.startswith(prefix) and path.endswith(".swift")), None)


def require(condition, message):
    if not condition:
        raise ValueError(message)


def nonnegative(value):
    return type(value) is int and value >= 0


def sha256_file(path):
    hash_ = hashlib.sha256()
    with Path(path).open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            hash_.update(chunk)
    return hash_.hexdigest()


def git(root, *args):
    return subprocess.check_output(["git", "-C", str(root), *args], stderr=subprocess.PIPE)


def resolve_commit(root, ref):
    result = git(root, "rev-parse", "--verify", "--end-of-options", ref + "^{commit}").decode().strip()
    require(re.fullmatch(r"[0-9a-f]{40}", result), "unsupported or ambiguous Git commit")
    return result


def tracked_tree(root, target):
    """All tracked regular files, including the actual full test harness and resources."""
    records = git(root, "ls-tree", "-r", "-z", "--full-tree", target)
    inventory = {}
    for record in records.split(b"\0"):
        if not record:
            continue
        meta, path_bytes = record.split(b"\t", 1)
        path = path_bytes.decode("utf-8", "surrogateescape")
        mode, kind, digest = meta.decode().split(" ")
        require(kind == "blob" and mode in ("100644", "100755"), f"nonregular tracked input: {path}")
        inventory[path] = digest
    require(inventory.get("Package.swift"), "target package manifest is missing")
    return inventory


def tracked_sources(root, target):
    records = git(root, "ls-tree", "-r", "-z", "--full-tree", target, "--", "myCoder/Sources", "myCoder/Lint")
    inventory = {}
    for record in records.split(b"\0"):
        if not record:
            continue
        meta, path_bytes = record.split(b"\t", 1)
        path = path_bytes.decode("utf-8", "surrogateescape")
        if not path.endswith(".swift"):
            continue
        require(module_for(path), f"unmapped production source: {path}")
        mode, kind, digest = meta.decode().split(" ")
        require(kind == "blob" and mode in ("100644", "100755"), f"nonregular production source: {path}")
        inventory[path] = digest
    require(inventory, "empty target source inventory")
    return inventory


def diff_scope(root, base, target):
    args = ("--no-renames", "--no-ext-diff", "--no-textconv")
    prefix = ("myCoder/Sources", "myCoder/Lint")
    names = git(root, "diff", "--name-only", "-z", *args, base, target, "--", *prefix)
    paths = {p.decode("utf-8", "surrogateescape") for p in names.split(b"\0") if p.endswith(b".swift")}
    modules = {module_for(path) for path in paths}
    require(None not in modules, "changed production Swift path has no module mapping")
    patch = git(root, "-c", "core.quotePath=false", "diff", *args, "--text", "--no-color",
                "--unified=0", "--inter-hunk-context=0", "--src-prefix=a/", "--dst-prefix=b/",
                base, target, "--", *prefix)
    changes = changed_lines(patch.decode("utf-8", "surrogateescape"), canonical=True)
    return modules, {p: lines for p, lines in changes.items() if p in paths}, hashlib.sha256(patch).hexdigest()


def source_identity(root, filename, inventory, verified):
    """Normalize only an explicitly provided checkout root; reject foreign project maps."""
    raw = Path(filename)
    candidate = (root / raw).resolve()
    try:
        path = candidate.relative_to(root).as_posix()
    except ValueError:
        require(not any(prefix in filename for prefix in MODULE_ROOTS.values()),
                f"foreign project source in export: {filename}")
        return None
    if not module_for(path):
        if path.endswith(".swift") and path.startswith(("myCoder/Sources/", "myCoder/Lint/")):
            raise ValueError(f"unmapped source in export: {path}")
        return None
    require(path in inventory, f"source not in selected target: {path}")
    if path not in verified:
        data = candidate.read_bytes()
        actual = hashlib.sha1(b"blob " + str(len(data)).encode() + b"\0" + data).hexdigest()
        require(actual == inventory[path], f"artifact source bytes differ from target: {path}")
        # Physical source lines, excluding the terminal newline's empty split.
        verified[path] = data.count(b"\n") + int(bool(data) and not data.endswith(b"\n"))
    return path


def snapshot_digest(root, inventory):
    """Validate the complete production source set against the pinned commit."""
    root = Path(root).resolve(strict=True)
    observed = set()
    for prefix in MODULE_ROOTS.values():
        folder = root / prefix
        if not folder.exists():
            continue
        for source in folder.rglob("*.swift"):
            if source.is_file():
                require(source.resolve() == source, f"symlinked production source: {source}")
                observed.add(source.relative_to(root).as_posix())
    require(observed == set(inventory), "production source set differs from target inventory")
    verified = {}
    for path in sorted(inventory):
        require(source_identity(root, str(root / path), inventory, verified) == path,
                f"source snapshot identity missing: {path}")
    # Exact UTF-8 paths and Git blob identity for every production Swift source.
    return hashlib.sha256(json.dumps(sorted(inventory.items()), ensure_ascii=True,
                                     separators=(",", ":")).encode("utf-8")).hexdigest()


def complete_snapshot_digest(root, inventory):
    """Validate all Git inputs including Package.swift, test sources and fixtures.

    Only root .git metadata and a non-symlink .build artifact directory are
    excluded. An untracked build input or a focused/reduced copied test suite
    cannot obtain the same full-target receipt.
    """
    root = Path(root).resolve(strict=True)
    observed = set()
    for dirname, dirs, names in os.walk(root, followlinks=False):
        here = Path(dirname)
        if here == root:
            if ".build" in dirs:
                require(not (root / ".build").is_symlink(), "symlinked build cache")
                dirs.remove(".build")
            if ".git" in dirs:
                dirs.remove(".git")
            if ".git" in names:
                names.remove(".git")
        for name in dirs:
            require(not (here / name).is_symlink(), f"symlinked tracked directory: {here / name}")
        for name in names:
            candidate = here / name
            require(candidate.is_file() and not candidate.is_symlink(),
                    f"nonregular source/test input: {candidate}")
            observed.add(candidate.relative_to(root).as_posix())
    require(observed == set(inventory), "complete tracked input set differs from target (use an exact private archive)")
    for path, expected in sorted(inventory.items()):
        candidate = root / path
        data = candidate.read_bytes()
        digest = hashlib.sha1(b"blob " + str(len(data)).encode() + b"\0" + data).hexdigest()
        require(digest == expected, f"complete tracked input bytes differ from target: {path}")
    return hashlib.sha256(json.dumps(sorted(inventory.items()), ensure_ascii=True,
                                     separators=(",", ":")).encode("utf-8")).hexdigest()


def validate_test_receipt(path, target, snapshot, tracked_snapshot, artifact):
    """Validate evidence from the external successful full-target test run.

    The runner must record each snapshot at the stated before/after time.
    Matching a current source file alone cannot prove the binary's build input.
    This checks the supplied evidence, not its author's trustworthiness.
    """
    path = Path(path).resolve(strict=True)
    raw = path.read_bytes()
    note = json.loads(raw)
    required = {"targetCommit", "sourceRoot", "sourceSnapshotBefore", "sourceSnapshotAfter",
                "trackedSnapshotBefore", "trackedSnapshotAfter", "testTarget", "command", "exitCode", "testLog", "testLogSHA256",
                "binarySHA256", "profileSHA256"}
    require(isinstance(note, dict) and required <= set(note), "incomplete full-target test receipt")
    require(note["targetCommit"] == target and note["sourceSnapshotBefore"] == snapshot
            and note["sourceSnapshotAfter"] == snapshot, "test source snapshots do not match target")
    require(note["trackedSnapshotBefore"] == tracked_snapshot
            and note["trackedSnapshotAfter"] == tracked_snapshot,
            "complete tracked test input snapshots do not match target")
    require(str(Path(note["sourceRoot"]).resolve(strict=True)) == artifact["root"],
            "test receipt belongs to another source root")
    require(note["binarySHA256"] == artifact["binarySHA256"] and note["profileSHA256"] == artifact["profileSHA256"],
            "test receipt belongs to other binary/profile bytes")
    test_target = note["testTarget"]
    require(isinstance(test_target, str) and re.fullmatch(r"[a-zA-Z0-9_]+", test_target),
            "invalid scoped test target")
    command = note["command"]
    expected = ["--enable-code-coverage", "--jobs", "8", "--no-parallel"]
    require(isinstance(command, list) and all(isinstance(arg, str) for arg in command)
            and command[:2] == ["./scripts/test-module.sh", test_target]
            and Counter(command[2:]) == Counter(expected), "test receipt is not an unfiltered 8-job coverage run")
    require(type(note["exitCode"]) is int and note["exitCode"] == 0, "test run did not succeed")
    log_path = Path(note["testLog"])
    require(log_path.is_absolute(), "test log path must be explicit")
    log = log_path.read_bytes()
    require(hashlib.sha256(log).hexdigest() == note["testLogSHA256"], "test log bytes changed")
    text = log.decode("utf-8", errors="replace")
    swift = re.findall(r"^✔ Test run with (\d+) tests? in \d+ suites? passed after [^\n]+$", text, re.M)
    xctest = re.findall(r"Executed (\d+) tests?, with 0 failures \(0 unexpected\)", text)
    require(any(int(count) > 0 for count in swift + xctest), "test log has no successful nonempty test run")
    require(not re.search(r"^✘ Test run with .* failed", text, re.M), "test log reports a failed final run")
    return {"target": test_target, "receiptSHA256": hashlib.sha256(raw).hexdigest(),
            "logSHA256": note["testLogSHA256"], "sourceSnapshotSHA256": snapshot,
            "trackedSnapshotSHA256": tracked_snapshot, "binarySHA256": note["binarySHA256"], "profileSHA256": note["profileSHA256"]}


def segment_hits(segments, max_line):
    """Compute the line mapping from LLVM segment fields; cross-check against LCOV below.

    LLVM's file-level mapping includes regions carried across source lines,
    new counted region entries and excluded/skipped intervals. The source
    algorithm is version-sensitive; neither this interpretation nor a summary
    is used alone. Reference: LLVM CoverageMapping.cpp LineCoverageStats;
    JSON layout: llvm/tools/llvm-cov/CoverageExporterJson.cpp.
    """
    require(isinstance(segments, list), "missing detailed JSON segments")
    grouped = defaultdict(list)
    last = (0, 0)
    for entry in segments:
        require(isinstance(entry, list) and len(entry) == 6, "unsupported JSON segment layout")
        line, col, count, has, entered, gap = entry
        require(nonnegative(line) and nonnegative(col) and line > 0 and col > 0
                and nonnegative(count) and (has or count == 0) and all(type(x) is bool for x in (has, entered, gap)),
                "invalid JSON segment")
        require((line, col) > last and line <= max_line + 1, "unordered or out-of-source JSON segment")
        grouped[line].append(entry)
        last = (line, col)
    if not grouped:
        return {}
    lines, previous = {}, None
    for line in range(min(grouped), max(grouped) + 1):
        here = grouped.get(line, [])
        entries = [x for x in here if x[3] and x[4] and not x[5]]
        begins_skip = bool(here and not here[0][3] and here[0][4])
        mapped = (not begins_skip and (bool(previous and previous[3]) or bool(entries)))
        mapped = mapped or any(x[3] and x[4] for x in here)
        if mapped:
            require(line <= max_line, "JSON maps a line beyond source EOF")
            lines[line] = any(x[2] > 0 for x in entries) or bool(previous and previous[2] > 0)
        if here:
            previous = here[-1]
    return lines


def union_bits(left, right):
    for key, hit in right.items():
        left[key] = left.get(key, False) or hit


def json_maps(document, identify, lengths):
    require(document.get("type") == "llvm.coverage.json.export", "not LLVM coverage JSON")
    data = document.get("data")
    require(isinstance(data, list) and data, "no JSON coverage data")
    mapped, branches = {}, {}
    for entry in data:
        files = entry.get("files")
        require(isinstance(files, list), "invalid LLVM file list")
        for record in files:
            path = identify(record["filename"])
            if path is None:
                continue
            hits = segment_hits(record.get("segments"), lengths[path])
            summary = record["summary"]["lines"]
            actual = {"LF": len(hits), "LH": sum(hits.values())}
            reported = {"LF": summary["count"], "LH": summary["covered"]}
            require(all(nonnegative(x) for x in reported.values()), "invalid JSON line summary")
            require(actual == reported or summary_can_overcount(reported, actual),
                    f"implausible JSON line summary: {path}")
            union_bits(mapped.setdefault(path, {}), hits)
            b = branch_map(record, lengths[path])
            if path in branches:
                branches[path] = join_branches(branches[path], b)
            else:
                branches[path] = b
    return mapped, branches


def branch_map(record, max_line):
    """Only use unequivocal file branch outcome coordinates. Empty is not 100%."""
    raw = record.get("branches")
    summary = record.get("summary", {}).get("branches")
    if not isinstance(raw, list) or not isinstance(summary, dict):
        return None
    count, covered = summary.get("count"), summary.get("covered")
    if not (nonnegative(count) and nonnegative(covered) and count == 2 * len(raw)
            and covered <= count):
        return None
    hits = {}
    for item in raw:
        if not (isinstance(item, list) and len(item) == 9 and all(nonnegative(x) for x in item)):
            return None
        start, col, end, end_col, yes, no, file_id, expansion, kind = item
        if not (0 < start <= end <= max_line and col > 0 and end_col > 0
                and (start, col) < (end, end_col)):
            return None
        key = (start, col, end, end_col, file_id, expansion, kind)
        if key in hits:
            return None  # Ambiguous duplicate/expansion, never merge unrelated outcomes.
        hits[key] = (yes > 0, no > 0)
    if sum(sum(pair) for pair in hits.values()) != covered:
        return None
    return hits


def join_branches(first, second):
    if first is None or second is None or first.keys() != second.keys():
        return None
    return {k: tuple(a or b for a, b in zip(first[k], second[k])) for k in first}


def lcov_maps(text, identify, lengths):
    """Union exact DA records and retain independent native branch outcome totals."""
    result, branch_maps = {}, {}
    current, hits, totals, path = False, {}, {}, None
    branch_hits, branch_totals, branch_invalid = {}, {}, False
    for row in text.replace("\r\n", "\n").split("\n"):
        if row.startswith("SF:"):
            require(not current, "unfinished LCOV file")
            path, current, hits, totals = identify(row[3:]), True, {}, {}
            branch_hits, branch_totals, branch_invalid = {}, {}, False
        elif row == "end_of_record":
            require(current, "LCOV record terminator without SF")
            if path is not None:
                actual = {"LF": len(hits), "LH": sum(hits.values())}
                require(bool(hits) or totals.get("LF") == 0, f"empty LCOV record: {path}")
                require(all(actual[key] == value for key, value in totals.items())
                        or summary_can_overcount(totals, actual), f"implausible LCOV summary: {path}")
                union_bits(result.setdefault(path, {}), hits)
                expected_branches = {"BRF": len(branch_hits), "BRH": sum(branch_hits.values())}
                observed = branch_hits if not branch_invalid and branch_totals == expected_branches else None
                if path in branch_maps:
                    previous = branch_maps[path]
                    if previous is None or observed is None or previous.keys() != observed.keys():
                        observed = None
                    else:
                        observed = {key: previous[key] or observed[key] for key in previous}
                branch_maps[path] = observed
            current = False
        elif row.startswith(("BRDA:", "BRF:", "BRH:")):
            require(current, "LCOV branch data without SF")
            if path is None:
                continue
            key, value = row.split(":", 1)
            if key == "BRDA":
                parts = value.split(",")
                if (len(parts) != 4 or not all(re.fullmatch(r"[0-9]+", p) for p in parts[:3])
                        or not (parts[3] == "-" or re.fullmatch(r"[0-9]+", parts[3]))):
                    branch_invalid = True
                    continue
                coordinate = tuple(map(int, parts[:3]))
                if not 0 < coordinate[0] <= lengths[path] or coordinate in branch_hits:
                    branch_invalid = True
                    continue
                branch_hits[coordinate] = parts[3] != "-" and int(parts[3]) > 0
            elif key in branch_totals or not re.fullmatch(r"[0-9]+", value):
                branch_invalid = True
            else:
                branch_totals[key] = int(value)
        elif row.startswith(("DA:", "LF:", "LH:")):
            require(current, "LCOV data without SF")
            if path is None:
                continue
            key, value = row.split(":", 1)
            if key == "DA":
                parts = value.split(",")
                require(len(parts) in (2, 3) and all(re.fullmatch(r"[0-9]+", p) for p in parts[:2]),
                        "malformed LCOV DA")
                line, count = map(int, parts[:2])
                require(0 < line <= lengths[path] and line not in hits, "duplicate or out-of-source LCOV DA")
                hits[line] = count > 0
            else:
                require(key not in totals and re.fullmatch(r"[0-9]+", value), "malformed LCOV total")
                totals[key] = int(value)
        elif row.lstrip().startswith(("BRDA", "BRF", "BRH")):
            # A malformed branch-looking record must not vanish beside valid
            # BRF:0/BRH:0 and be mistaken for a proven zero-outcome witness.
            require(current, "malformed LCOV branch data without SF")
            if path is not None:
                branch_invalid = True
    require(not current, "unfinished LCOV record")
    return result, branch_maps


def branch_outcomes_agree(records, native):
    """Compare complete reported outcome counts and hits by physical start line."""
    if records is None or native is None:
        return False
    # JSON retains columns and expansion identity; LCOV supplies line and
    # branch IDs. Keep the detailed JSON map, never guess a column mapping.
    expected = Counter((key[0], hit) for key, pair in records.items() for hit in pair)
    observed = Counter((key[0], hit) for key, hit in native.items())
    return expected == observed


def read_pair(document, lcov, artifact_root, inventory):
    lengths = {}
    root = Path(artifact_root).resolve(strict=True)

    def identify(filename):
        require(isinstance(filename, str) and filename, "invalid coverage filename")
        return source_identity(root, filename, inventory, lengths)

    json_lines, branches = json_maps(document, identify, lengths)
    native, native_branches = lcov_maps(lcov, identify, lengths)
    # JSON zero-line records may legitimately be absent from LCOV. A
    # nonempty map must have the same exact file/line/hit in both exports.
    require({p: m for p, m in json_lines.items() if m} == {p: m for p, m in native.items() if m},
            "JSON segment / native LCOV line maps differ")
    require(set(native) <= set(json_lines), "LCOV has a file absent from JSON")
    require(json_lines, "no target production source recorded")
    # An explicit paired empty map is distinct from absent, malformed, or
    # disagreeing branch witnesses; only the former demonstrates no metric.
    for path, records in branches.items():
        if not branch_outcomes_agree(records, native_branches.get(path)):
            branches[path] = None
    return json_lines, branches


def export_pair(tool, root, binary, profile, inventory):
    binary, profile = Path(binary).resolve(strict=True), Path(profile).resolve(strict=True)
    identity = {"binarySHA256": sha256_file(binary), "profileSHA256": sha256_file(profile)}
    cmd = [str(tool), "export", str(binary), "-instr-profile", str(profile), "-num-threads=8"]
    def native_export(options):
        result = subprocess.run(cmd + options, cwd=root, capture_output=True, check=True, timeout=180)
        require(not result.stderr.strip(), "LLVM export emitted diagnostics: " + result.stderr.decode(errors="replace")[:500])
        return result.stdout

    raw = native_export(["-format=text", "-skip-functions", "-skip-expansions"])
    lcov = native_export(["-format=lcov"])
    maps, branches = read_pair(json.loads(raw), lcov.decode("utf-8"), root, inventory)
    require(identity == {"binarySHA256": sha256_file(binary), "profileSHA256": sha256_file(profile)},
            "coverage artifacts changed during export")
    identity.update({"root": str(root), "binary": str(binary), "profile": str(profile),
                     "jsonSHA256": hashlib.sha256(raw).hexdigest(), "lcovSHA256": hashlib.sha256(lcov).hexdigest()})
    return maps, branches, identity


def metric(bits, threshold, *, complete=True):
    total, count = len(bits), sum(bits)
    return {"hit": count, "executable": total, "percent": round(100 * count / total, 4) if total else None,
            "status": ("incomplete" if not complete else "not_applicable" if not total
                       else "pass" if 100 * count >= threshold * total else "fail")}


def changed_branches(path, branches, changed, pure):
    records = branches.get(path)
    if records is None:
        return {"status": "unavailable", "hit": None, "executable": None, "percent": None,
                "evidence": "missing_or_inconsistent_branch_witness", "pureLogicRequired": pure}
    active = [pair for (start, _, end, end_col, *_), pair in records.items()
              if any(start <= line <= end - (end_col == 1 and end > start) for line in changed)]
    if not records:
        return {"status": "unavailable_or_no_branch_records", "hit": None, "executable": None, "percent": None,
                "evidence": "paired_explicit_zero_branch_outcomes", "pureLogicRequired": pure}
    result = metric([hit for pair in active for hit in pair], Fraction(100))
    result["pureLogicRequired"] = pure
    return result


def aggregate(inventory, modules, change, lines, branches, threshold, pure_paths):
    result = {}
    for module in sorted(modules):
        sources = sorted(p for p in inventory if module_for(p) == module)
        absent = [p for p in sources if p not in lines]
        diff_paths = sorted(p for p in change if module_for(p) == module)
        missed_changes = [p for p in diff_paths if p not in lines]
        all_bits = [hit for p in sources for hit in lines.get(p, {}).values()]
        selected = {p: {n: hit for n, hit in lines.get(p, {}).items() if n in change[p]} for p in diff_paths}
        diff_bits = [hit for items in selected.values() for hit in items.values()]
        result[module] = {
            "allLines": metric(all_bits, threshold, complete=not absent),
            "changedLines": metric(diff_bits, threshold, complete=not missed_changes),
            "sourceFiles": len(sources), "filesWithoutCoverageRecord": absent,
            "changedFilesWithoutCoverageRecord": missed_changes,
            "changedFiles": {p: {"hit": sum(hits.values()), "executable": len(hits),
                                 "missed": sorted(n for n, hit in hits.items() if not hit)}
                             for p, hits in selected.items()},
            "changedBranches": {p: changed_branches(p, branches, change[p], p in pure_paths) for p in diff_paths},
        }
    return result


def required_branch_records(metrics):
    return {p: record for module in metrics.values()
            for p, record in module["changedBranches"].items() if record["pureLogicRequired"]}


def acceptance_result(metrics, receipts_complete, pure_declared):
    """Book A7.07: 100% changed pure-logic outcomes where the metric is available."""
    lines = [m[k]["status"] for m in metrics.values() for k in ("allLines", "changedLines")]
    branches = [r["status"] for r in required_branch_records(metrics).values()]
    # The paired explicit zero-outcome witness satisfies only the conditional
    # availability clause, never a measured percentage or missing evidence.
    branch_evidence_states = {"pass", "fail", "not_applicable", "unavailable_or_no_branch_records"}
    if (not metrics or not receipts_complete or not pure_declared or "incomplete" in lines
            or any(s not in branch_evidence_states for s in branches)):
        return 2
    return 1 if "fail" in lines or "fail" in branches else 0


def branch_availability(metrics):
    records = required_branch_records(metrics)
    return {
        "measuredChangedOutcomePaths": sorted(p for p, r in records.items() if r["status"] in ("pass", "fail")),
        "noChangedMappedOutcomePaths": sorted(p for p, r in records.items() if r["status"] == "not_applicable"),
        "noMetricPairedZeroPaths": sorted(p for p, r in records.items()
                                         if r["status"] == "unavailable_or_no_branch_records"),
        "missingOrInconsistentPaths": sorted(p for p, r in records.items() if r["status"] == "unavailable"),
    }


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", required=True, type=Path, help="Git checkout defining baseline and target")
    parser.add_argument("--base")
    parser.add_argument("--target", required=True)
    parser.add_argument("--snapshot-only", action="store_true")
    parser.add_argument("--source-root", type=Path, help="actual build root for snapshot-only")
    parser.add_argument("--artifact", nargs=3, action="append", default=[], metavar=("ROOT", "BINARY", "PROFILE"))
    parser.add_argument("--artifact-receipt", action="append", default=[], type=Path,
                        help="one exact test receipt per artifact, in the same order")
    parser.add_argument("--required-test-target", action="append", default=[],
                        help="optional extra required full-test target; canonical graph is always included")
    parser.add_argument("--llvm-cov", type=Path, help="absolute LLVM coverage executable")
    parser.add_argument("--threshold", type=Fraction, default=Fraction(95))
    parser.add_argument("--pure-logic-path", action="append", default=[], help="explicit changed source file, not inferred")
    parser.add_argument("--no-pure-logic-changes", action="store_true",
                        help="explicit reviewed exception; do not infer from an omitted list")
    args = parser.parse_args(argv)
    try:
        require(0 <= args.threshold <= 100, "threshold must be 0..100")
        root = args.root.resolve(strict=True)
        target = resolve_commit(root, args.target)
        inventory = tracked_sources(root, target)
        tree = tracked_tree(root, target)
        if args.snapshot_only:
            source = (args.source_root or root).resolve(strict=True)
            print(json.dumps({"targetCommit": target, "sourceRoot": str(source),
                              "sourceFiles": len(inventory), "trackedFiles": len(tree),
                              "sourceSnapshotSHA256": snapshot_digest(source, inventory),
                              "trackedSnapshotSHA256": complete_snapshot_digest(source, tree)}, indent=2))
            return 0
        require(args.base and args.llvm_cov and args.artifact, "coverage requires --base, --llvm-cov and artifacts")
        require(not args.artifact_receipt or len(args.artifact_receipt) == len(args.artifact),
                "supply exactly one receipt per artifact in artifact order")
        require(not args.no_pure_logic_changes or not args.pure_logic_path, "conflicting pure-logic declarations")
        tool = args.llvm_cov.resolve(strict=True)
        base = resolve_commit(root, args.base)
        require(git(root, "merge-base", "--is-ancestor", base, target) == b"", "base must precede target")
        modules, change, patch_hash = diff_scope(root, base, target)
        require(set(args.pure_logic_path) <= set(change), "pure-logic list must name changed production files")
        coverage, branch_data, artifacts, receipts, snapshots, full_snapshots = {}, {}, [], [], {}, {}
        for index, (artifact_root, binary, profile) in enumerate(args.artifact):
            artifact_root = Path(artifact_root).resolve(strict=True)
            if artifact_root not in snapshots:
                snapshots[artifact_root] = snapshot_digest(artifact_root, inventory)
                full_snapshots[artifact_root] = complete_snapshot_digest(artifact_root, tree)
            maps, branches, identity = export_pair(tool, artifact_root, binary, profile, inventory)
            if args.artifact_receipt:
                receipts.append(validate_test_receipt(args.artifact_receipt[index], target,
                    snapshots[artifact_root], full_snapshots[artifact_root], identity))
            for path, hits in maps.items():
                union_bits(coverage.setdefault(path, {}), hits)
                branch_data[path] = join_branches(branch_data[path], branches[path]) if path in branch_data else branches[path]
            artifacts.append(identity)
        # Recheck the full source set after all exports, not merely measured files.
        for source, snapshot in snapshots.items():
            require(snapshot_digest(source, inventory) == snapshot, "artifact source set changed during export")
            require(complete_snapshot_digest(source, tree) == full_snapshots[source],
                    "artifact complete tracked inputs changed during export")
        metrics = aggregate(inventory, modules, change, coverage, branch_data, args.threshold, set(args.pure_logic_path))
        require(set(args.required_test_target) <= set(TEST_TARGET_MODULES), "unknown extra automatic test target")
        required_targets = sorted(set(required_test_targets(tree, modules)) | set(args.required_test_target))
        missing_targets = sorted(set(required_targets) - {r["target"] for r in receipts})
        receipts_complete = bool(required_targets) and len(receipts) == len(artifacts) and not missing_targets
        pure_declared = bool(args.pure_logic_path) or args.no_pure_logic_changes
        result = acceptance_result(metrics, receipts_complete, pure_declared)
        summary = {"base": base, "target": target, "diffSHA256": patch_hash,
                   "llvmVersion": subprocess.check_output([str(tool), "--version"]).decode().splitlines()[0],
                   "threshold": str(args.threshold), "scope": "production Swift targets, whole module + changed executable lines",
                   "proofLimit": "Exact production and complete tracked input snapshots (package manifest, tests, harness and resources), paired exports and supplied full-test receipts checked. Does not authenticate the external receipt writer or prove actual UI/provider behaviour.",
                   "branchScope": "100% of changed pure-logic outcomes when paired LLVM records are available; "
                                  "validated paired zero has no metric, never 100%; missing/inconsistent is incomplete",
                   "branchAvailability": branch_availability(metrics),
                   "pureLogicPaths": sorted(args.pure_logic_path), "noPureLogicChangesDeclared": args.no_pure_logic_changes,
                   "requiredTestTargets": required_targets, "missingTestTargets": missing_targets,
                   "testReceipts": receipts, "testReceiptsComplete": receipts_complete,
                   "acceptance": "pass" if result == 0 else "failed_threshold" if result == 1 else "incomplete",
                   "artifacts": artifacts, "modules": metrics}
        print(json.dumps(summary, ensure_ascii=True, indent=2))
        return result
    except (OSError, TypeError, ValueError, KeyError, subprocess.SubprocessError) as error:
        print(f"module-coverage: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())

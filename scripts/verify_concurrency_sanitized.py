#!/usr/bin/env python3
"""Check the focused macOS TSan run really executed every required method."""
import argparse
import math
from pathlib import Path
from xml.etree import ElementTree as ET


REQUIRED = {
    "MyCoderStorageTests": {
        "DatabaseManagerConcurrencyTests": {
            "inFlightQuerySurvivesReset()",
            "concurrentReopenOpensOneConnection()",
            "reopenedConnectionIsPublishedAfterSchemaPreparation()",
            "queriesWhileConnectionIsSwapped()",
            "concurrentProjectPinTogglesPreserveParity()",
        },
    },
    "MyCoderServicesExecutionTests": {
        "DeadlineTimerConcurrencyTests": {
            "concurrentSchedulesFireOnce()",
            "overdueBatchFiresByDeadline()",
            "earlierDeadlineFiresFirst()",
        },
    },
    "MyCoderServicesLoggingTests": {
        "LoggingConcurrencyStressTests": {
            "generationLogKeepsEveryEntry()",
            "consoleFileKeepsEveryLine()",
        },
    },
    "MyCoderServicesTests": {
        "StdioMCPSessionConcurrencyTests": {
            "listsTools()",
            "concurrentCallsRouteById()",
            "silentServerTimesOut()",
            "terminateWakesPendingRequest()",
            "peerClosesWithoutCompleteReply(mode:)",
            "lastCompleteReplyWinsOverPeerEOF()",
            "prematureReplyDoesNotReachFutureRequest()",
            "exactResponseUnderContention()",
        },
        "QuotaGateStressTests": {"exactlyLimitPasses()"},
    },
}


def checked_test_ids(target: str, report: Path) -> set[tuple[str, str]]:
    expected = REQUIRED[target]
    root = ET.parse(report).getroot()
    if root.tag != "testsuites" or len(root) != 1:
        raise ValueError("not a Swift Testing xUnit receipt")
    result = root[0]
    if result.tag != "testsuite" or result.get("name") != "TestResults":
        raise ValueError("missing Swift Testing results")
    if any(result.get(key) != "0" for key in ("failures", "errors", "skipped")):
        raise ValueError("a sanitized test failed or was skipped")
    if result.get("tests") != str(len(result)):
        raise ValueError("Swift Testing totals do not match receipt entries")

    ran = set()
    owners = {f"{target}.{name}": name for name in expected}
    for case in result:
        suite = owners.get(case.get("classname", ""))
        name = case.get("name", "")
        if case.tag != "testcase" or suite is None or not name:
            raise ValueError("unexpected test outside the scheduled suites")
        if len(case):
            raise ValueError(f"{suite}/{name}: failed, skipped or incomplete")
        duration = float(case.get("time", "nan"))
        if not math.isfinite(duration) or duration < 0:
            raise ValueError(f"{suite}/{name}: invalid completion time")
        identity = (suite, name)
        if identity in ran:
            raise ValueError(f"{suite}/{name}: repeated test in receipt")
        ran.add(identity)

    missing = {(suite, name) for suite, names in expected.items() for name in names} - ran
    if missing:
        raise ValueError("missing tests: " + ", ".join(f"{suite}/{name}" for suite, name in sorted(missing)))
    return ran


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("target", choices=sorted(REQUIRED))
    parser.add_argument("report", type=Path)
    args = parser.parse_args()
    try:
        ran = checked_test_ids(args.target, args.report)
    except (ET.ParseError, OSError, ValueError) as exc:
        parser.exit(1, f"{args.target}: {exc}\n")
    for suite, name in sorted(ran):
        print(f"{args.target}.{suite}/{name}: passed")


if __name__ == "__main__":
    main()

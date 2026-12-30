"""Check the same unit artifact during testing and before packaging."""
import json
import os
from pathlib import Path
import re
import sqlite3
import sys


PUBLIC_REPO = "flashjj-code/OOTD-release"
PREFIX = "test://com.apple.xcode/OOTD/OOTDTests/"
PRIVATE = "Test skipped - private testdata unavailable（仅本地/已授权环境）"
ALLOWED = {
    "AIScenarioTests/testCPrivateTestdataWhenAvailable": "Test skipped - private testdata unavailable",
    "RealVisionRegressionTests/testRealVisionRegression": "Test skipped - skip: no secret",
    "BorderTrimmerPrivateFixtureTests/testPrivateScreenshotsAreNotTrimmed": PRIVATE,
    "BorderTrimmerPrivateFixtureTests/testPrivateScreenshotsWithSyntheticBordersTrimBackToOriginalSize": PRIVATE,
    "BorderTrimmerPrivateFixtureTests/testPrivateWardrobeFirstFiveAreNotTrimmed": PRIVATE,
    "BorderTrimmerPrivateFixtureTests/testRealScreenshotBlackStatusBarAndHomeBarTrim": PRIVATE,
    "BorderTrimmerPrivateFixtureTests/testRealScreenshotWhiteStatusBarVariantTrim": PRIVATE,
    "BorderTrimmerPrivateFixtureTests/testRealScreenshotStatusBarWithSmallExtraWordsTrim": PRIVATE,
    "BorderTrimmerPrivateFixtureTests/testRealScreenshotMirroredStatusBarElementsTrim": PRIVATE,
    "BorderTrimmerPrivateFixtureTests/testRealScreenshotHorizontallyFlippedTrim": PRIVATE,
    "BorderTrimmerPrivateFixtureTests/testRealScreenshotOversizedElementFallsBackWithoutEatingContent": PRIVATE,
    "BorderTrimmerPrivateFixtureTests/testRealScreenshotSideSmallColorBlocksAndRightMirrorAreNotTrimmed": PRIVATE,
    "BorderTrimmerPrivateFixtureTests/testRealScreenshotPureSideBordersAreTrimmed": PRIVATE,
}


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def verify(root, repository):
    summary = json.loads((root / "unit-summary.json").read_text())
    passed = summary["passedTests"]
    skipped = summary["skippedTests"]
    require(passed > 0 and skipped >= 0 and summary["failedTests"] == 0
            and summary["totalTestCount"] == passed + skipped, "unit counts")
    require(not skipped or repository == PUBLIC_REPO, "skip outside release repository")

    log = (root / "unit.log").read_text(errors="replace")
    events = re.findall(r"Test Case '-\[OOTDTests\.(\w+) (test\w+)\]' (passed|skipped|failed) \(", log)
    expected = {"passed": "Success", "skipped": "Skipped"}
    logged = {f"{suite}/{case}": expected[status] for suite, case, status in events}
    require(len(events) == len(logged) == passed + skipped, "missing or duplicate test log")
    require(ALLOWED.keys() <= logged.keys(), "conditional test absent from unit run")
    require(len(re.findall(r"Test Case '.*?' skipped \(", log)) == skipped, "skip log count")

    database = (root / "unit.xcresult/database.sqlite3").resolve()
    with sqlite3.connect(database.as_uri() + "?mode=ro", uri=True) as connection:
        runs = connection.execute("""
            SELECT cases.identifierURL, runs.result, runs.skipNotice_fk, notices.message
            FROM TestCaseRuns AS runs
            LEFT JOIN TestCases AS cases ON cases.rowid = runs.testCase_fk
            LEFT JOIN SkipNotices AS notices ON notices.rowid = runs.skipNotice_fk
        """).fetchall()
    require(len(runs) == len(logged), "xcresult count")
    verified = {}
    for identifier, result, notice, reason in runs:
        require(identifier.startswith(PREFIX), "unexpected test target")
        case = identifier[len(PREFIX):]
        require(logged.pop(case, None) == result, "log and xcresult disagree")
        if result == "Skipped":
            require(case in ALLOWED and reason == ALLOWED[case], "unapproved skip or reason")
            verified[case] = reason
        else:
            require(result == "Success" and notice is None, "unexpected test result or notice")
    require(len(verified) == skipped and not logged, "incomplete skip evidence")
    return verified


if __name__ == "__main__":
    verified = verify(Path("build"), os.environ["REPOSITORY"])
    evidence = json.dumps(verified, sort_keys=True, separators=(",", ":"))
    print("Verified unit skips", evidence)
    if sys.argv[1:] == ["unit"]:
        with open(os.environ["GITHUB_OUTPUT"], "a") as out:
            print(f"skipped={len(verified)}", file=out)
            print(f"verified_private_skip={str(bool(verified)).lower()}", file=out)
            print(f"evidence={evidence}", file=out)
    else:
        require(sys.argv[1:] == ["ipa"], "unknown phase")
        require(os.environ["UNIT_SKIPPED"] == str(len(verified))
                and os.environ["VERIFIED_PRIVATE_SKIP"] == str(bool(verified)).lower()
                and os.environ["UNIT_EVIDENCE"] == evidence, "unit and package evidence disagree")

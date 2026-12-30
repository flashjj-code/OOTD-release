"""Compare a synthetic backup ZIP, a fresh store read, and the all-cards scroll."""

import argparse
from collections import Counter
from hashlib import sha256
from io import BytesIO
import json
import math
from pathlib import Path
import sys
from uuid import UUID
from zipfile import BadZipFile, ZipFile


EXPECTED = Counter((
    "seed_olive_outer", "seed_white_bag", "seed_black_shoes", "seed_camel_bottom",
    "seed_white_shirt", "seed_denim_bottom", "seed_navy_top", "seed_black_coat_b",
    "seed_black_coat_a",
))
FRAME_TOLERANCE = 3  # points
WINTER_LOOK_IDS = ["seed_look_winter"]


def scroll_counts(scroll):
    if not scroll["reachedTop"] or not scroll["settled"]:
        raise ValueError("scroll did not start at the top and settle at the bottom")
    screens = scroll["screens"]
    if len(screens) < 3 or screens[-1] != screens[-2]:
        raise ValueError("scroll lacks two matching terminal samples")

    seen = Counter()
    previous = {}
    moved = False
    for index, rows in enumerate(screens):
        current = {}
        for card in rows:
            card_id = card.get("id")
            x, y = card["x"], card["y"]
            if not card_id or not math.isfinite(x) or not math.isfinite(y):
                raise ValueError(f"screen {index}: missing ID or invalid frame")
            if card_id in current:
                raise ValueError(f"screen {index}: duplicate card {card_id}")
            current[card_id] = (x, y)
        if not current:
            raise ValueError(f"screen {index}: no hittable cards")
        entered = current.keys() - previous.keys()
        reappeared = entered & seen.keys()
        if reappeared:
            raise ValueError(f"screen {index}: IDs reappeared after leaving the upward sweep: {sorted(reappeared)}")
        if previous:
            overlap = previous.keys() & current.keys()
            if len(overlap) < 2:
                raise ValueError(f"screen {index}: fewer than two common cards to establish continuity")
            dx = [current[key][0] - previous[key][0] for key in overlap]
            dy = [current[key][1] - previous[key][1] for key in overlap]
            if max(map(abs, dx)) > FRAME_TOLERANCE or max(dy) - min(dy) > FRAME_TOLERANCE:
                raise ValueError(f"screen {index}: overlapping IDs do not move together")
            if max(dy) > FRAME_TOLERANCE:
                raise ValueError(f"screen {index}: cards moved down during the upward sweep")
            moved |= max(dy) < -FRAME_TOLERANCE
        seen.update(entered)
        previous = current
    if not moved:
        raise ValueError("no upward movement observed")
    return seen


def require_nine(source, actual):
    if actual != EXPECTED:
        raise ValueError(f"{source}: missing={dict(EXPECTED - actual)}, extra={dict(actual - EXPECTED)}")


def run_uuid(value):
    if not isinstance(value, str):
        raise ValueError("missing run UUID")
    parsed = UUID(value)
    if str(parsed) != value.lower() or parsed.version != 4:
        raise ValueError("run ID must be a hyphenated version-4 UUID")
    return parsed


def uptime_ns(evidence, field):
    value = evidence.get(field)
    if type(value) is not int or not 0 < value < 2**64:
        raise ValueError(f"{field} must be a positive UInt64 monotonic uptime in nanoseconds")
    return value


def match_run(payload, restore, scroll):
    run = run_uuid(restore.get("runID"))
    if run != run_uuid(scroll.get("runID")):
        raise ValueError("restore and scroll belong to different runs")
    if sha256(payload).hexdigest() != restore.get("archiveSHA256"):
        raise ValueError("ZIP content does not match the selected archive SHA-256")
    if restore.get("readError"):
        raise ValueError(f"independent store read failed: {restore['readError']}")
    restored = uptime_ns(restore, "restoreCompletedUptimeNs")
    first_screen = uptime_ns(scroll, "firstScreenStartedUptimeNs")
    if restored >= first_screen:
        raise ValueError("restore readback must finish strictly before first screen acquisition")
    return str(run)


def verify_items(backup, restore, scroll):
    exported = Counter(item["id"] for item in backup["wardrobeItems"])
    require_nine("supplied ZIP", exported)
    require_nine("selected archive", Counter(restore["importedIDs"]))
    persisted = Counter(restore["persistedIDs"])
    require_nine("persisted store", persisted)
    reachable = scroll_counts(scroll)
    require_nine("reachable cards", reachable)
    return {
        "zipIDs": sorted(exported.elements()), "persistedIDs": sorted(persisted.elements()),
        "scrollIDs": sorted(reachable.elements()), "screens": len(scroll["screens"]),
    }


def verify_import(backup, restore, scroll):
    if scroll.get("winterDeletedBeforeImport") is not True:
        raise ValueError("winter look deletion was not observed before import")
    zip_winter = [look["id"] for look in backup["looks"] if look["season"] == "winter"]
    if zip_winter != WINTER_LOOK_IDS or restore.get("persistedWinterLookIDs") != WINTER_LOOK_IDS:
        raise ValueError("winter look ID missing or duplicated in ZIP or independent store read")
    return {"winterLookID": WINTER_LOOK_IDS[0]}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    parser.add_argument("restore", type=Path)
    parser.add_argument("scroll", type=Path)
    parser.add_argument("--test-result", choices=("passed", "failed", "skipped", "unknown"), default="unknown",
                        help="Result from the correlated xcresult; never inferred from evidence")
    args = parser.parse_args()
    report = {
        "testResult": args.test_result, "nineItemsComplete": None, "importEffective": None,
        "archiveName": args.archive.name,
    }
    try:
        restore = json.loads(args.restore.read_bytes())
        scroll = json.loads(args.scroll.read_bytes())
        if not isinstance(restore, dict) or not isinstance(scroll, dict):
            raise ValueError("restore and scroll evidence must be JSON objects")
        report.update(selectedArchiveName=restore.get("archiveName"), beforeCount=scroll.get("beforeCount"),
                      terminalCount=scroll.get("terminalCount"))
        payload = args.archive.read_bytes()
        report["runID"] = match_run(payload, restore, scroll)
        report.update(archiveSHA256=restore["archiveSHA256"],
                      restoreCompletedUptimeNs=restore["restoreCompletedUptimeNs"],
                      firstScreenStartedUptimeNs=scroll["firstScreenStartedUptimeNs"])
        with ZipFile(BytesIO(payload)) as archive:
            backup = json.loads(archive.read("data.json"))
    except (OSError, BadZipFile, KeyError, TypeError, ValueError) as error:
        report["correlationError"] = str(error)
    else:
        for key, check in (("nineItemsComplete", verify_items), ("importEffective", verify_import)):
            try:
                report.update(check(backup, restore, scroll))
            except (KeyError, TypeError, ValueError) as error:
                report[key] = False
                report[key + "Error"] = str(error)
            else:
                report[key] = True
    print(json.dumps(report, indent=2))
    return 0 if report["nineItemsComplete"] and report["importEffective"] else 1


if __name__ == "__main__":
    sys.exit(main())

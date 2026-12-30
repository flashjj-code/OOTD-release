"""Verify both real scroll sweeps without reclassifying the XCTest count assertion."""
import argparse
from collections import Counter
import json
import math
from pathlib import Path
import sys
from uuid import UUID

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


def verify_trace(trace, side, previous_end):
    counts = []
    screens = []
    for sample in trace["screens"]:
        start, end, raw = (sample[key] for key in ("startedUptimeNs", "endedUptimeNs", "rawCount"))
        if (any(type(n) is not int for n in (start, end, raw))
                or not 0 <= previous_end < start <= end < 2**64 or raw < 0):
            raise ValueError(f"{side}: invalid sample timing or AX count")
        previous_end = end
        if raw < len(sample["cards"]):
            raise ValueError(f"{side}: raw AX count is smaller than the hittable card count")
        counts.append(raw)
        screens.append(sample["cards"])
    identities = scroll_counts(dict(trace, screens=screens))
    require_nine(side, identities)
    terminal = trace["terminalCount"]
    if type(terminal) is not int or terminal < 0:
        raise ValueError(f"{side}: missing or invalid separate terminal AX count")
    if terminal != counts[-1]:
        raise ValueError(f"{side}: terminal AX count disagrees with the last sample")
    return {"rawCounts": counts, "terminalCount": terminal, "ids": sorted(identities)}, previous_end


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("attachment", type=Path)
    args = parser.parse_args()
    try:
        evidence = json.loads(args.attachment.read_bytes())
        run_id = UUID(evidence["runID"])
        if run_id.version != 4 or evidence["runID"].lower() != str(run_id):
            raise ValueError("invalid run UUID")
        before, last = verify_trace(evidence["before"], "before", 0)
        after, _ = verify_trace(evidence["after"], "after", last)
    except (OSError, KeyError, TypeError, ValueError, AttributeError) as error:
        print(f"Incomplete or mismatched card evidence: {error}", file=sys.stderr)
        return 1
    print(json.dumps({
        "runID": str(run_id), "nineItemsComplete": True, "before": before, "after": after,
        "rawTerminalCountsEqual": before["terminalCount"] == after["terminalCount"],
    }, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())

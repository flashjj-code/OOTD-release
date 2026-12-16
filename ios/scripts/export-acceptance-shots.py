"""Export XCTest PNGs under their acceptance path and step names."""

import json
import re
import shutil
import sys
from pathlib import Path


def export(source: Path, output: Path) -> None:
    manifest = json.loads((source / "manifest.json").read_text(encoding="utf-8"))
    count = 0
    for test in manifest:
        for attachment in test["attachments"]:
            exported = source / attachment["exportedFileName"]
            if exported.suffix.lower() != ".png":
                continue
            suggested = attachment["suggestedHumanReadableName"]
            step = re.match(r"(?P<path>[SD][A-Za-z0-9-]+)-(?P<number>\d{3})-(?P<label>[a-z0-9-]+)", suggested)
            if step:
                directory = output / step["path"]
                name = f"{step['number']}-{step['label']}.png"
            else:
                if not attachment.get("isAssociatedWithFailure"):
                    continue
                directory = output / "failures"
                name = exported.name
            directory.mkdir(parents=True, exist_ok=True)
            target = directory / name
            if target.exists():
                raise ValueError(f"Duplicate acceptance screenshot: {target}")
            shutil.copyfile(exported, target)
            count += bool(step)
    if not count:
        raise ValueError("No named acceptance screenshots were exported")


if __name__ == "__main__":
    export(Path(sys.argv[1]), Path(sys.argv[2]))

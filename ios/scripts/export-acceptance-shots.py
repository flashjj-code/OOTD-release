"""Export XCTest PNGs under their acceptance path and step names."""

import json
import re
import shutil
import sys
from pathlib import Path


def export(source: Path, output: Path) -> None:
    manifest = json.loads((source / "manifest.json").read_text(encoding="utf-8"))
    count = 0
    for index, test in enumerate(manifest, 1):
        for attachment in test["attachments"]:
            exported = source / attachment["exportedFileName"]
            if exported.suffix.lower() != ".png":
                continue
            suggested = attachment["suggestedHumanReadableName"]
            step = re.match(r"(?P<path>[A-Za-z0-9][A-Za-z0-9-]*?)-(?P<number>[0-9]{3})-(?P<label>[A-Za-z0-9-]+)", suggested)
            if step:
                directory = output / step["path"]
                if step["path"] == "BatchImport":
                    # 两条混合导入用例共用起始步骤。只取安全的用例名，避免把类名中的 / 当目录。
                    identifier = test.get("testIdentifier") or test.get("testName") or ""
                    case = re.sub(r"[^A-Za-z0-9_-]+", "-", identifier.split("/")[-1]).strip("-")
                    directory /= case or f"test-{index}"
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


def self_test() -> None:
    from tempfile import TemporaryDirectory

    with TemporaryDirectory() as temp:
        source = Path(temp)
        output = source / "shots"
        manifest = source / "manifest.json"
        tests = []
        expected = {}
        for case, paths in [
            ("testRetry", ["BatchImport", "BatchMoreAnchor", "RetryAnchor", "S1B-S5A", "D01", "U10"]),
            ("testSave", ["BatchImport"]),
        ]:
            attachments = []
            for path in paths:
                filename = f"{case}-{path}.png"
                (source / filename).write_bytes(filename.encode())
                attachments.append({"exportedFileName": filename,
                                    "suggestedHumanReadableName": f"{path}-001-open-menu.png"})
                directory = f"BatchImport/{case}" if path == "BatchImport" else path
                expected[f"{directory}/001-open-menu.png"] = filename.encode()
            tests.append({"testIdentifier": f"AcceptanceTests/{case}()", "attachments": attachments})
        manifest.write_text(json.dumps(tests), encoding="utf-8")
        export(source, output)
        actual = {p.relative_to(output).as_posix(): p.read_bytes() for p in output.rglob("*.png")}
        if actual != expected:
            raise AssertionError(actual)
        manifest.write_text("[]", encoding="utf-8")
        try:
            export(source, output)
        except ValueError as error:
            if str(error) != "No named acceptance screenshots were exported":
                raise
        else:
            raise AssertionError("Empty manifest accepted")


if __name__ == "__main__":
    if sys.argv[1:] == ["--self-test"]:
        self_test()
        print("OK")
    else:
        export(Path(sys.argv[1]), Path(sys.argv[2]))

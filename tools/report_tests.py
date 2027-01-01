"""Says in the job's summary how the tests went that only report on iOS 27.

    python3 tools/report_tests.py rest.xcresult=PebbleTests/VoiceTests.swift,… app.xcresult=…

Failed tests are only reported. But it fails itself when a run broke down: no readable result,
fewer tests than the files have, or nothing that says why xcodebuild failed (RED, a list of results).
"""

import json
import os
import re
import subprocess
import sys
from pathlib import Path


def tests_in(files: list[str]) -> int:
    return sum(len(re.findall(r"^    func test\w+\(", Path(f).read_text(), re.M)) for f in files)


def summary(result: str) -> dict | None:
    command = ["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", result]
    answer = subprocess.run(command, capture_output=True, text=True)
    try:
        return json.loads(answer.stdout)
    except ValueError:
        return None


def report(result: str, there: int, is_red: bool) -> tuple[list[str], bool, bool]:
    """The lines, whether tests failed, and whether the run broke down."""
    found = summary(result)
    if found is None:
        return [f"**{result}: NO RESULT, the run broke down**"], False, True
    ran = found["passedTests"] + found["failedTests"]
    lines = [f"{result}: {found['passedTests']} of {there} passed"]
    for failure in found.get("testFailures", []):
        text = " ".join(failure["failureText"].split()).replace("`", "'")
        lines.append(f"- {failure['testIdentifierString']}: `{text[:400]}`")
    if ran < there:
        lines.append(f"- **THE RUN BROKE DOWN: only {ran} of {there} tests ran**")
    elif is_red and not found["failedTests"]:
        lines.append("- **THE RUN BROKE DOWN: it failed, but no test did**")
    broke = ran < there or (is_red and not found["failedTests"])
    return lines, found["failedTests"] > 0, broke


def main() -> int:
    red = os.environ.get("RED", "").split()
    lines, failed, broke = [], False, False
    for argument in sys.argv[1:]:
        result, files = argument.split("=")
        more, has_failed, has_broken = report(result, tests_in(files.split(",")), result in red)
        lines += ["", *more]
        failed |= has_failed
        broke |= has_broken
    title = "the run broke down" if broke else "tests failed (only reported)" if failed else "all green"
    text = "\n".join([f"## iOS 27: {title}", *lines, ""])
    print(text)
    for name, more in (("GITHUB_STEP_SUMMARY", text), ("GITHUB_OUTPUT", f"failed={str(failed).lower()}\n")):
        if path := os.environ.get(name):
            with open(path, "a") as file:
                file.write(more)
    return 1 if broke else 0


if __name__ == "__main__":
    sys.exit(main())

"""Says in the job's summary how the tests went that only report on iOS 27.

    python3 tools/report_tests.py rest.xcresult=PebbleTests/VoiceTests.swift,… app.xcresult=…

Failed tests are only reported. But it fails itself when the app crashed, by the words of a test or by a
crash report of the Mac (so all of them count: for CI, where the Mac is new), and when a run broke down:
no readable result, fewer tests than the files have, or nothing that says why xcodebuild failed
(RED, a list of results).
"""

import json
import os
import re
import subprocess
import sys
from pathlib import Path

# Of Xcode for the logic tests, which run in the app, and of AppTests.swift.
CRASH = re.compile(r"\bcrashed\b|^Crash:|THE APP CRASHED")


def tests_in(files: list[str]) -> int:
    return sum(len(re.findall(r"^    func test\w+\(", Path(f).read_text(), re.M)) for f in files)


def crash_reports() -> list[str]:
    folder = Path.home() / "Library/Logs/DiagnosticReports"
    return sorted(file.name for file in folder.glob("**/Pebble*") if file.suffix in {".ips", ".crash"})


def cases(result: str) -> list[dict] | None:
    command = ["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", result]
    answer = subprocess.run(command, capture_output=True, text=True)
    try:
        return list(inside(json.loads(answer.stdout)["testNodes"], "Test Case"))
    except (ValueError, KeyError):
        return None


def inside(nodes: list[dict], kind: str):
    for node in nodes:
        if node.get("nodeType") == kind:
            yield node
        else:
            yield from inside(node.get("children", []), kind)


def report(result: str, there: int, is_red: bool) -> tuple[list[str], set[str]]:
    """The lines, and what happened: failed, crashed, broke."""
    found = cases(result)
    if found is None:
        return [f"**{result}: NO RESULT, the run broke down**"], {"broke"}
    passed = sum(test.get("result") == "Passed" for test in found)
    failed = [test for test in found if test.get("result") == "Failed"]
    lines, what = [f"{result}: {passed} of {there} passed"], set()
    for test in failed:
        what.add("failed")
        for message in inside(test.get("children", []), "Failure Message"):
            text = " ".join(message["name"].split()).replace("`", "'")
            crash = CRASH.search(text)
            if crash:
                what.add("crashed")
            lines.append(f"- {'**CRASH** ' if crash else ''}{test['nodeIdentifier']}: `{text[:400]}`")
    ran = passed + len(failed)
    if ran < there:
        what.add("broke")
        lines.append(f"- **THE RUN BROKE DOWN: only {ran} of {there} tests ran**")
    elif is_red and not failed:
        what.add("broke")
        lines.append("- **THE RUN BROKE DOWN: it failed, but no test did**")
    return lines, what


def main() -> int:
    red = os.environ.get("RED", "").split()
    lines, what = [], set()
    for argument in sys.argv[1:]:
        result, files = argument.split("=")
        more, happened = report(result, tests_in(files.split(",")), result in red)
        lines += ["", *more]
        what |= happened
    for name in crash_reports():
        lines += ["", f"- **CRASH** report of the Mac: `{name}`"]
        what.add("crashed")
    titles = {"crashed": "the app crashed", "broke": "the run broke down", "failed": "tests failed (only reported)"}
    title = next((titles[name] for name in titles if name in what), "all green")
    text = "\n".join([f"## iOS 27: {title}", *lines, ""])
    print(text)
    for name, more in (("GITHUB_STEP_SUMMARY", text), ("GITHUB_OUTPUT", f"failed={str(bool(what)).lower()}\n")):
        if path := os.environ.get(name):
            with open(path, "a") as file:
                file.write(more)
    return 1 if what & {"crashed", "broke"} else 0


if __name__ == "__main__":
    sys.exit(main())

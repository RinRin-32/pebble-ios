#!/usr/bin/env python3
"""Fails when a tracked file holds something that does not belong in a public repo.

Secrets are the job of gitleaks in CI; this looks for team ids, mail addresses
and names of private servers. It tests itself first with planted values.
"""

import re
import subprocess
import sys

RULES = {
    "team id": re.compile(r"DEVELOPMENT_TEAM\s*=\s*\"?[A-Z0-9]{10}(?![A-Z0-9_])"),
    "mail address": re.compile(r"[\w.+-]+@[\w-]+(?:\.[\w-]+)*\.[A-Za-z]{2,}"),
    "server name": re.compile(r"[\w-]+(?:\.[\w-]+)*\.ts\.net"),
    "address": re.compile(r"(?<![\d.])(?:10|192\.168|172\.(?:1[6-9]|2\d|3[01])|100\.(?:6[4-9]|[7-9]\d|1[01]\d|12[0-7]))(?:\.\d{1,3}){1,3}(?![\d.])"),
}
# Only these values are fine, not the lines they are on.
FINE = re.compile(r".*@(?:.*\.)?example\.(?:com|org)|noreply@anthropic\.com|.*\bexample\.ts\.net|10\.0\.0\.1|100\.(?:64\.0\.(?:0|1|300)|127\.255\.254|64\.0)|pebble\.example\.com@evil\.com")

# Put together here, so that this file does not find itself.
PLANTED = {
    "team id": ["DEVELOPMENT_TEAM = " + "AB12CD34EF", 'DEVELOPMENT_TEAM="' + "AB12CD34EF" + '";'],
    "mail address": ["me" + "@" + "mail.org", "a@example.com me" + "@" + "mail.org"],
    "server name": ["https://box.tail1234" + ".ts.net/", "x.example.ts.net box.tail1234" + ".ts.net"],
    "address": ["192.168" + ".1.20", "100.101" + ".102.103"],
}
HARMLESS = "DEVELOPMENT_TEAM = YOUR_TEAM_ID a@example.com my-server.example.ts.net 10.0.0.1 version 17.0"


def find(text: str) -> list[str]:
    return [name for name, rule in RULES.items() for hit in rule.findall(text) if not FINE.fullmatch(hit)]


def main() -> int:
    for name, lines in PLANTED.items():
        for line in lines:
            assert find(line) == [name], f"the check itself is broken: {name}"
    assert find(HARMLESS) == [], "the check itself is broken: harmless text"

    files = subprocess.run(["git", "ls-files", "-z"], check=True, capture_output=True, text=True).stdout
    bad = 0
    for path in filter(None, files.split("\0")):
        with open(path, "rb") as file:
            data = file.read()
        if b"\0" in data:
            continue
        for number, line in enumerate(data.decode("utf-8").splitlines(), 1):
            for name in find(line):
                print(f"{path}:{number}: {name}")  # not the value: this log is public
                bad += 1
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())

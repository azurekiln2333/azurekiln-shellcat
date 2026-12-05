#!/usr/bin/env python3
"""Require the existing SSH regression cases to pass, not silently skip."""

import json
import os
from pathlib import Path
import sys


if os.environ.get("RUNNER_ENVIRONMENT") != "github-hosted":
    raise SystemExit("SSH verification must run on a GitHub-hosted runner.")
if os.environ.get("RUNNER_OS") != "Windows":
    raise SystemExit("The preserved SSH fixture must be verified on Windows.")
if len(sys.argv) != 2:
    raise SystemExit("Usage: verify-ssh-tests.py <full-suite-json-report>")

expected = {
    "a command sent to an interactive shell does not kill the session",
    "a non-echoing shell is not treated as a secret prompt",
}
suites = set()
tests = {}
finished = set()
complete = False
for line in Path(sys.argv[1]).read_text(encoding="utf-8-sig").splitlines():
    if not line.startswith("{"):
        continue
    try:
        event = json.loads(line)
    except json.JSONDecodeError:
        continue
    if event.get("type") == "suite":
        suite = event["suite"]
        path = suite.get("path", "").replace("\\", "/")
        if path.split("/")[-2:] == ["test", "ssh_integration_test.dart"]:
            suites.add(suite["id"])
    elif event.get("type") == "testStart":
        test = event["test"]
        if test.get("suiteID") in suites and test["name"] in expected:
            tests[test["id"]] = test["name"]
    elif event.get("type") == "testDone" and event.get("testID") in tests:
        name = tests[event["testID"]]
        if event.get("result") != "success" or event.get("skipped", False):
            raise SystemExit(f"SSH regression was failed or skipped: {name}")
        finished.add(name)
    elif event.get("type") == "done":
        complete = event.get("success") is True
if finished != expected or not complete:
    raise SystemExit(
        "The full suite did not finish successfully with both SSH regression "
        "tests executed."
    )
print("PASS: both existing SSH regression tests executed successfully without skips.")
with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as summary:
    summary.write(
        "### Windows SSH regressions\n\n"
        "The complete test suite passed. Both existing cases in "
        "test/ssh_integration_test.dart executed successfully without skips "
        "against the preserved fake_sshd.py fixture.\n"
    )

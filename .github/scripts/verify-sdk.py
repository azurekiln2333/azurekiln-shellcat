#!/usr/bin/env python3
"""Reject SDK drift before resolving any application dependency."""

import json
import os
from pathlib import Path
import sys


if os.environ.get("RUNNER_ENVIRONMENT") != "github-hosted":
    raise SystemExit("SDK verification must run on a GitHub-hosted runner.")

sdk = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
expected = {
    "frameworkVersion": os.environ["FLUTTER_VERSION"],
    "frameworkRevision": os.environ["FLUTTER_COMMIT"],
    "dartSdkVersion": os.environ["DART_VERSION"],
}
for key, value in expected.items():
    if sdk.get(key) != value:
        raise SystemExit(f"SDK mismatch for {key}: expected {value}, got {sdk.get(key)!r}")
print(f"PASS Flutter {expected['frameworkVersion']} ({expected['frameworkRevision']}), Dart {expected['dartSdkVersion']}")
summary = os.environ.get("GITHUB_STEP_SUMMARY")
if summary:
    with open(summary, "a", encoding="utf-8") as stream:
        stream.write("### Verified SDK\n\n")
        for key, value in expected.items():
            stream.write(f"- {key}: `{value}`\n")

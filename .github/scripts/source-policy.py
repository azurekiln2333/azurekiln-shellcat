#!/usr/bin/env python3
"""Check the tracked tree only; never print credential contents."""

import os
from pathlib import Path, PurePosixPath
import re
import subprocess
import sys


def main():
    if os.environ.get("RUNNER_ENVIRONMENT") != "github-hosted":
        raise SystemExit("Source policy must run on a GitHub-hosted runner.")

    root = Path(__file__).resolve().parents[2]
    os.chdir(root)
    tracked = subprocess.check_output(["git", "ls-files", "-z"]).decode(
        "utf-8", errors="strict"
    ).split("\0")
    tracked = [name for name in tracked if name]
    paths = set(tracked)
    failures = []

    for name in (
        "AGENTS.md", "pubspec.yaml", "pubspec.lock",
        ".trellis/.version", ".trellis/.developer",
        ".claude/settings.json", ".codex/config.toml", ".codex/hooks.json",
        ".pi/settings.json", ".pi/extensions/trellis/index.ts",
        ".agents/skills/trellis-before-dev/SKILL.md",
        ".agents/skills/trellis-start/SKILL.md",
    ):
        if name not in paths or not (root / name).is_file():
            failures.append(f"Missing tracked required file: {name}")
        elif not (root / name).read_bytes().strip():
            failures.append(f"Required file is empty: {name}")
    version = root / ".trellis/.version"
    if version.is_file() and version.read_text(encoding="utf-8-sig").strip() != "0.6.17":
        failures.append(".trellis/.version must contain exactly 0.6.17")
    for prefix in (".claude/", ".codex/", ".pi/", ".agents/"):
        if not any(name.startswith(prefix) for name in tracked):
            failures.append(f"Missing tracked portable integration: {prefix}")

    # Deliberately retain native source such as generated_plugin_registrant.*,
    # Xcode project files, lockfiles, source icons and Trellis history.
    forbidden_dirs = {
        "build", ".dart_tool", ".pub-cache", ".gradle", ".cxx", ".hvigor",
        "node_modules", "oh_modules", "pods", ".symlinks", "ephemeral",
        "__pycache__", ".pytest_cache", ".idea", ".vscode", ".runtime", ".tmp", "_tmp",
    }
    forbidden_names = {
        ".ds_store", "thumbs.db", ".flutter", ".flutter_tool_state",
        ".flutter-plugins", ".flutter-plugins-dependencies", "local.properties",
        "key.properties", "keystore.properties", "signing.properties",
        "credentials.json", "credentials", "auth.json", "token.json",
        "settings.local.json", "generated.xcconfig", "flutter_export_environment.sh",
        "package_config.json", "package_graph.json", "id_rsa", "id_ed25519",
        ".credentials.json",
    }
    forbidden_local_paths = {
        ".trellis/.template-hashes.json",
        ".claude/history.jsonl", ".codex/history.jsonl", ".codex/session_index.jsonl",
        ".pi/history.jsonl",
    }
    raw_session_prefixes = (
        ".agents/sessions/", ".claude/projects/", ".claude/sessions/",
        ".codex/sessions/", ".codex/archived_sessions/",
        ".pi/sessions/", ".pi/agent/sessions/",
    )
    forbidden_extensions = {
        ".apk", ".aab", ".ipa", ".hap", ".app", ".dmg", ".exe", ".dll",
        ".so", ".dylib", ".o", ".obj", ".class", ".pyc", ".pyo", ".log",
        ".iml", ".jks", ".keystore", ".p12", ".pfx", ".p7b", ".cer",
        ".mobileprovision", ".provisionprofile", ".key", ".pem",
    }
    # Content checks report categories and paths, never the matched bytes.
    credential_patterns = (
        ("private key", re.compile(rb"-----BEGIN (?:RSA |EC |OPENSSH |DSA |ENCRYPTED )?PRIVATE KEY-----")),
        ("GitHub token", re.compile(rb"\bgh[pousr]_[A-Za-z0-9]{20,}\b|\bgithub_pat_[A-Za-z0-9_]{30,}\b")),
        ("AWS access key", re.compile(rb"\b(?:AKIA|ASIA)[A-Z0-9]{16}\b")),
    )
    for name in tracked:
        path = PurePosixPath(name)
        lowered = name.lower()
        reason = None
        if any(part.lower() in forbidden_dirs for part in path.parts[:-1]):
            reason = "build/cache/runtime directory"
        elif path.name.lower() in forbidden_names or lowered in forbidden_local_paths:
            reason = "machine-local/generated/credential file"
        elif path.suffix.lower() in forbidden_extensions:
            reason = "build artifact or signing material"
        elif (path.name.lower() == "buildinfo.json5"
              and lowered != "ohos/entry/src/main/resources/rawfile/buildinfo.json5"):
            # Keep the original static rawfile resource, not generated profiles.
            reason = "generated build identity"
        elif path.name.lower() == ".env" or (
            path.name.lower().startswith(".env.")
            and not path.name.lower().endswith((".example", ".sample", ".template"))
        ):
            reason = "environment credentials"
        elif "resources/rawfile/flutter_assets/" in lowered:
            reason = "generated Flutter OHOS assets"
        elif lowered.startswith(raw_session_prefixes):
            reason = "agent session state"
        if reason:
            failures.append(f"Forbidden tracked {reason}: {name}")
        file = root / name
        if file.is_file() and not file.is_symlink():
            data = file.read_bytes()
            for category, pattern in credential_patterns:
                if pattern.search(data):
                    failures.append(f"Credential signature ({category}) in tracked file: {name}")

    if failures:
        for message in failures:
            print(f"::error::{message}")
        print(f"Source policy failed with {len(failures)} finding(s). No file contents were printed.")
        return 1
    print(f"PASS: {len(tracked)} tracked files; Trellis 0.6.17, developer identity and portable integrations preserved; no forbidden paths or credential signatures.")
    return 0


if __name__ == "__main__":
    sys.exit(main())

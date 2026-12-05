#!/usr/bin/env python3
"""Package complete cloud build outputs and immutable provenance, never secrets."""

import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tarfile
import zipfile


if os.environ.get("RUNNER_ENVIRONMENT") != "github-hosted":
    raise SystemExit("Artifact packaging must run on a GitHub-hosted runner.")

root = Path(__file__).resolve().parents[2]
os.chdir(root)
target = os.environ["BUILD_TARGET"]
output = root / "build/ci-artifacts" / target
output.mkdir(parents=True, exist_ok=False)
base = f"azurekiln-shellcat-{target}"


def require(path):
    if not path.is_file() or path.stat().st_size == 0:
        raise SystemExit(f"Missing or empty required build output: {path.relative_to(root)}")


def one_app(directory):
    apps = sorted(directory.glob("*.app"))
    if len(apps) != 1:
        raise SystemExit(f"Expected exactly one .app in {directory.relative_to(root)}, found {len(apps)}")
    return apps[0]


def zip_tree(directory, destination, prefix=""):
    # Preserve POSIX modes and symlinks, especially inside the unsigned IPA.
    with zipfile.ZipFile(destination, "w", zipfile.ZIP_DEFLATED) as archive:
        for item in sorted(directory.rglob("*")):
            name = (Path(prefix) / item.relative_to(directory)).as_posix()
            if item.is_symlink():
                info = zipfile.ZipInfo(name)
                info.create_system = 3
                info.external_attr = item.lstat().st_mode << 16
                archive.writestr(info, os.readlink(item))
            else:
                archive.write(item, name)


if target == "android":
    source = root / "build/app/outputs/flutter-apk/app-release.apk"
    require(source)
    shutil.copy2(source, output / f"{base}-debug-signed.apk")
elif target == "web":
    source = root / "build/web"
    require(source / "index.html")
    require(source / "main.dart.js")
    zip_tree(source, output / f"{base}.zip")
elif target == "windows":
    source = root / "build/windows/x64/runner/Release"
    # Sibling app-installers.yml checks this data/flutter_assets layout.
    for name in (
        "terminax.exe", "flutter_windows.dll", "data/icudtl.dat", "data/app.so",
        "data/flutter_assets/AssetManifest.bin",
    ):
        require(source / name)
    zip_tree(source, output / f"{base}-unsigned.zip", base)
elif target == "linux":
    source = root / "build/linux/x64/release/bundle"
    for name in (
        "terminax", "lib/libflutter_linux_gtk.so", "lib/libapp.so", "data/icudtl.dat",
        "data/flutter_assets/AssetManifest.bin",
    ):
        require(source / name)
    with tarfile.open(output / f"{base}-unsigned.tar.gz", "w:gz") as archive:
        archive.add(source, arcname=base)
elif target == "macos":
    source = one_app(root / "build/macos/Build/Products/Release")
    require(source / "Contents/Info.plist")
    require(source / "Contents/MacOS/terminax")
    # The pinned Flutter SDK bundles macOS assets in the versioned App framework.
    require(source / "Contents/Frameworks/App.framework/Versions/A/Resources/flutter_assets/AssetManifest.bin")
    with tarfile.open(output / f"{base}-unsigned.tar.gz", "w:gz") as archive:
        archive.add(source, arcname=source.name)
elif target == "ios":
    source = one_app(root / "build/ios/iphoneos")
    require(source / "Info.plist")
    require(source / "Runner")
    # Match the sibling unsigned-IPA gate before archiving the complete app.
    for framework in ("Flutter", "App"):
        require(source / "Frameworks" / f"{framework}.framework" / framework)
    zip_tree(source, output / f"{base}-unsigned.ipa", f"Payload/{source.name}")
else:
    raise SystemExit(f"Unsupported artifact target: {target}")

sdk = json.loads((Path(os.environ["RUNNER_TEMP"]) / "flutter-version.json").read_text(encoding="utf-8"))
revision = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
lock_hash = hashlib.sha256((root / "pubspec.lock").read_bytes()).hexdigest()
run_url = f"{os.environ['GITHUB_SERVER_URL']}/{os.environ['GITHUB_REPOSITORY']}/actions/runs/{os.environ['GITHUB_RUN_ID']}"
info = {
    "repository": os.environ["GITHUB_REPOSITORY"],
    "checkout_revision": revision,
    "event_revision": os.environ["GITHUB_SHA"],
    "event": os.environ["GITHUB_EVENT_NAME"],
    "ref": os.environ["GITHUB_REF"],
    "run_url": run_url,
    "run_attempt": os.environ["GITHUB_RUN_ATTEMPT"],
    "target": target,
    "runner_os": os.environ["RUNNER_OS"],
    "runner_arch": os.environ["RUNNER_ARCH"],
    "flutter_version": sdk["frameworkVersion"],
    "flutter_revision": sdk["frameworkRevision"],
    "dart_version": sdk["dartSdkVersion"],
    "pubspec_lock_sha256": lock_hash,
    "signing": os.environ["SIGNING_STATE"],
    "formal_signing": "Private qflistudio-release only; no production signing credentials used.",
}
(output / "BUILD_INFO.json").write_text(json.dumps(info, indent=2) + "\n", encoding="utf-8")
checksums = []
for file in sorted(output.iterdir()):
    digest = hashlib.sha256()
    with file.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    checksums.append(f"{digest.hexdigest()}  {file.name}")
(output / "SHA256SUMS").write_text("\n".join(checksums) + "\n", encoding="utf-8")
print(f"Packaged {target}: {', '.join(file.name for file in sorted(output.iterdir()))}")
with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as summary:
    summary.write(f"### {target} artifact\n\n")
    summary.write(f"- Checkout: `{revision}`\n- Run: {run_url}\n")
    summary.write(f"- Signing: {os.environ['SIGNING_STATE']}\n")
    summary.write("- GitHub artifact retention: 14 days. Includes full platform output, BUILD_INFO.json and SHA256SUMS.\n")
    summary.write("- Builds/packages are not runtime, installer or device validation. Formal signing remains private.\n")

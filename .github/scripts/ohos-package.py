#!/usr/bin/env python3
"""Stage unsigned OHOS HAP and APP packages with immutable CI provenance."""

from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import struct
import subprocess
import tempfile
import zipfile


if os.environ.get("RUNNER_ENVIRONMENT") != "github-hosted":
    raise SystemExit("OHOS package staging must run on a GitHub-hosted runner.")

ROOT = Path(__file__).resolve().parents[2]
os.chdir(ROOT)


def require_file(path: Path) -> None:
    if path.is_symlink() or not path.is_file() or path.stat().st_size == 0:
        raise SystemExit(f"Missing, empty, or linked OHOS package: {path.relative_to(ROOT)}")


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def read_json(path: Path) -> dict:
    label = str(path.relative_to(ROOT)) if path.is_relative_to(ROOT) else str(path)
    try:
        value = json.loads(path.read_text(encoding="utf-8-sig"))
    except (OSError, UnicodeError, json.JSONDecodeError) as error:
        raise SystemExit(f"Cannot read JSON metadata from {label}: {error}") from error
    if not isinstance(value, dict):
        raise SystemExit(f"Expected an object in {label}")
    return value


def temp_dir() -> Path:
    """Return an extract root under the runner temp area, never inside the checkout."""
    parent = Path(tempfile.gettempdir())
    if parent.is_symlink() or not parent.is_dir():
        raise SystemExit(f"Unsafe or missing temporary directory: {parent}")
    return Path(tempfile.mkdtemp(prefix="ohos-package-", dir=parent))


def validate_unsigned_layout(archive: zipfile.ZipFile, stream, *, size: int, label: str) -> None:
    """Reject prefixes, gaps/signing blocks, and bytes after the ZIP end record."""
    position = 0
    for info in sorted(archive.infolist(), key=lambda item: item.header_offset):
        if info.header_offset != position:
            raise SystemExit(f"Unexpected prefix, gap, or signing block in {label}")
        stream.seek(position)
        header = stream.read(30)
        if len(header) != 30:
            raise SystemExit(f"Truncated local ZIP header in {label}")
        fields = struct.unpack("<4s5H3I2H", header)
        if fields[0] != b"PK\x03\x04" or fields[2] != info.flag_bits:
            raise SystemExit(f"Invalid local ZIP header in {label}")
        name = stream.read(fields[9]).decode("utf-8" if fields[2] & 0x800 else "cp437")
        extra = stream.read(fields[10])
        if name != info.filename or len(extra) != fields[10] or fields[3] != info.compress_type:
            raise SystemExit(f"Local/central ZIP member mismatch in {label}")
        position += 30 + fields[9] + fields[10] + info.compress_size
        if fields[2] & 8:
            stream.seek(position)
            descriptor = stream.read(24)
            prefix = 4 if descriptor.startswith(b"PK\x07\x08") else 0
            zip64 = (fields[7] == 0xFFFFFFFF or fields[8] == 0xFFFFFFFF
                     or info.compress_size > 0xFFFFFFFF or info.file_size > 0xFFFFFFFF)
            if zip64:
                width = 20
                valid = (len(descriptor) >= prefix + width
                         and struct.unpack("<IQQ", descriptor[prefix:prefix + width])
                         == (info.CRC, info.compress_size, info.file_size))
            else:
                width = 12
                valid = (len(descriptor) >= prefix + width
                         and struct.unpack("<III", descriptor[prefix:prefix + width])
                         == (info.CRC, info.compress_size, info.file_size))
            if not valid:
                raise SystemExit(f"Invalid local ZIP data descriptor in {label}")
            position += prefix + width
        elif (fields[6] not in (info.CRC, 0)
              or fields[7] not in (info.compress_size, 0, 0xFFFFFFFF)
              or fields[8] not in (info.file_size, 0, 0xFFFFFFFF)):
            raise SystemExit(f"Local ZIP size or CRC mismatch in {label}")
    if position != archive.start_dir:
        raise SystemExit(f"Unexplained bytes or signing block before ZIP directory in {label}")

    stream.seek(max(0, size - 65557))
    tail = stream.read()
    end = tail.rfind(b"PK\x05\x06")
    if end < 0 or len(tail) - end < 22:
        raise SystemExit(f"Missing ZIP end record in {label}")
    record = struct.unpack("<4s4H2IH", tail[end:end + 22])
    if record[1] or record[2] or record[3] != record[4]:
        raise SystemExit(f"Multi-disk ZIP is not supported in {label}")
    if end + 22 + record[7] != len(tail):
        raise SystemExit(f"Trailing bytes or signing data after ZIP end record in {label}")
    if record[4] != len(archive.infolist()) or record[6] != archive.start_dir:
        raise SystemExit(f"Inconsistent ZIP directory in {label}")
    central_end = size - len(tail) + end
    if record[5] + record[6] != central_end:
        raise SystemExit(f"Unexplained central-directory bytes in {label}")


def archive_members(archive: zipfile.ZipFile, label: str) -> dict[str, zipfile.ZipInfo]:
    infos = archive.infolist()
    if not infos or len(infos) > 20_000:
        raise SystemExit(f"Invalid OHOS archive entry count: {label}")
    members: dict[str, zipfile.ZipInfo] = {}
    seen: set[str] = set()
    decoded_size = 0
    for info in infos:
        raw = info.filename
        name = raw[:-1] if info.is_dir() else raw
        parts = name.split("/")
        if (not name or raw != info.orig_filename or "\\" in name or ":" in name
                or any(ord(char) < 32 or ord(char) == 127 for char in name)
                or any(part in ("", ".", "..") for part in parts)):
            raise SystemExit(f"Unsafe ZIP member in {label}: {raw!r}")
        folded = name.casefold()
        if folded in seen:
            raise SystemExit(f"Duplicate or case-colliding ZIP member in {label}: {name!r}")
        seen.add(folded)
        mode = stat.S_IFMT(info.external_attr >> 16)
        if mode not in (0, stat.S_IFDIR if info.is_dir() else stat.S_IFREG):
            raise SystemExit(f"Non-regular ZIP member in {label}: {name!r}")
        if info.flag_bits & 1:
            raise SystemExit(f"Encrypted ZIP member in {label}: {name!r}")
        if not info.is_dir():
            if info.file_size > 512 * 1024 * 1024:
                raise SystemExit(f"Oversized ZIP member in {label}: {name!r}")
            decoded_size += info.file_size
            if decoded_size > 1024 * 1024 * 1024:
                raise SystemExit(f"Decoded ZIP content exceeds 1 GiB in {label}")
            members[name] = info
    for name in members:
        if any("/".join(name.split("/")[:index]) in members
               for index in range(1, len(name.split("/")))):
            raise SystemExit(f"Conflicting file/directory ZIP member in {label}: {name!r}")
    return members


def member_digests(archive: zipfile.ZipFile, members: dict[str, zipfile.ZipInfo], label: str) -> dict[str, tuple[int, str]]:
    result: dict[str, tuple[int, str]] = {}
    for name, info in sorted(members.items()):
        digest = hashlib.sha256()
        count = 0
        with archive.open(info) as stream:
            for block in iter(lambda: stream.read(1024 * 1024), b""):
                count += len(block)
                if count > info.file_size or count > 512 * 1024 * 1024:
                    raise SystemExit(f"Decoded ZIP member exceeds allowed size: {label}/{name}")
                digest.update(block)
        if count != info.file_size:
            raise SystemExit(f"Truncated decoded ZIP member: {label}/{name}")
        result[name] = (count, digest.hexdigest())
    return result


def check_hap_identity(document: dict, expected: dict[str, object], label: str) -> None:
    app = document.get("app")
    module = document.get("module")
    if not isinstance(app, dict):
        raise SystemExit(f"HAP has no app metadata: {label}")
    mismatches = {key: {"source": value, "package": app.get(key)}
                  for key, value in expected.items() if app.get(key) != value}
    if mismatches:
        raise SystemExit(f"HAP bundle/version differs from source config: {label}: {mismatches}")
    if type(app.get("versionCode")) is not int:
        raise SystemExit(f"HAP versionCode must be an integer: {label}")
    if not isinstance(module, dict) or (module.get("name"), module.get("type")) != ("entry", "entry"):
        raise SystemExit(f"Expected entry module in {label}")
    if app.get("debug") is True or module.get("debug") is True:
        raise SystemExit(f"Debug payload found in release package: {label}")
    if module.get("deliveryWithInstall") is not True or module.get("installationFree") is not False:
        raise SystemExit(f"HAP install flags differ from source module: {label}")


def check_pack_info(document: dict, expected: dict[str, object], label: str) -> None:
    summary = document.get("summary")
    app = summary.get("app") if isinstance(summary, dict) else None
    version = app.get("version") if isinstance(app, dict) else None
    if (not isinstance(app, dict) or app.get("bundleName") != expected["bundleName"]
            or not isinstance(version, dict) or type(version.get("code")) is not int
            or (version.get("name"), version.get("code"))
            != (expected["versionName"], expected["versionCode"])):
        raise SystemExit(f"APP pack.info bundle/version differs from source config: {label}")
    modules = summary.get("modules")
    if not isinstance(modules, list) or len(modules) != 1 or not isinstance(modules[0], dict):
        raise SystemExit(f"APP pack.info must contain exactly one module: {label}")
    distro = modules[0].get("distro")
    if not isinstance(distro, dict) or (distro.get("moduleName"), distro.get("moduleType")) != ("entry", "entry"):
        raise SystemExit(f"APP pack.info must describe the entry module: {label}")
    packages = document.get("packages")
    if (not isinstance(packages, list) or len(packages) != 1
            or not isinstance(packages[0], dict)
            or packages[0].get("moduleType") != "entry"
            or packages[0].get("name") != "entry-default"):
        raise SystemExit(f"APP pack.info must list the default entry package: {label}")


def inspect_hap(archive: zipfile.ZipFile, stream, *, size: int, label: str,
                expected: dict[str, object], require_pack: bool = False) -> tuple[dict[str, tuple[int, str]], dict | None]:
    validate_unsigned_layout(archive, stream, size=size, label=label)
    members = archive_members(archive, label)
    if "module.json" not in members or members["module.json"].file_size > 2 * 1024 * 1024:
        raise SystemExit(f"Missing or oversized module.json in {label}")
    try:
        module = json.loads(archive.read(members["module.json"]))
    except (UnicodeError, json.JSONDecodeError) as error:
        raise SystemExit(f"Invalid module.json in {label}: {error}") from error
    if not isinstance(module, dict):
        raise SystemExit(f"module.json is not an object in {label}")
    check_hap_identity(module, expected, label)
    if any(name.lower().endswith((".hap", ".hsp", ".app")) for name in members):
        raise SystemExit(f"Nested module package inside entry HAP: {label}")

    abis = {name.split("/")[1] for name in members if name.startswith("libs/") and name.count("/") >= 2}
    if abis != {"arm64-v8a"}:
        raise SystemExit(f"HAP ABI set is {sorted(abis)}, expected only arm64-v8a: {label}")
    for library in ("libflutter.so", "libapp.so"):
        path = f"libs/arm64-v8a/{library}"
        info = members.get(path)
        if info is None or info.file_size < 64:
            raise SystemExit(f"Missing or truncated {path} in {label}")
        with archive.open(info) as source:
            header = source.read(64)
        if (len(header) < 64 or header[:4] != b"\x7fELF" or header[4] != 2
                or header[5:7] != b"\x01\x01" or int.from_bytes(header[18:20], "little") != 183):
            raise SystemExit(f"{path} is not a little-endian ELF64 AArch64 library in {label}")

    pack = None
    if "pack.info" in members or require_pack:
        info = members.get("pack.info")
        if info is None or not 0 < info.file_size <= 2 * 1024 * 1024:
            raise SystemExit(f"Missing or oversized pack.info in {label}")
        try:
            pack = json.loads(archive.read(info))
        except (UnicodeError, json.JSONDecodeError) as error:
            raise SystemExit(f"Invalid pack.info in {label}: {error}") from error
        if not isinstance(pack, dict):
            raise SystemExit(f"pack.info is not an object in {label}")
        check_pack_info(pack, expected, label)

    signatures = (".rsa", ".dsa", ".ec", ".sf", ".p7b")
    if any(name.lower().startswith("meta-inf/") and name.lower().endswith(signatures) for name in members):
        raise SystemExit(f"Signing metadata found in unsigned package: {label}")
    return member_digests(archive, members, label), pack


def extract_nested_hap(archive: zipfile.ZipFile, info: zipfile.ZipInfo, destination: Path) -> int:
    """Stream the embedded HAP member to disk; it is a nested ZIP, never JSON."""
    if destination.exists() or destination.is_symlink():
        raise SystemExit(f"Refusing to overwrite nested HAP extraction target: {destination.name}")
    digest = hashlib.sha256()
    count = 0
    with archive.open(info) as source, destination.open("xb") as target:
        for block in iter(lambda: source.read(1024 * 1024), b""):
            count += len(block)
            if count > info.file_size:
                raise SystemExit(f"Nested HAP member exceeds its declared size: {info.filename}")
            digest.update(block)
            target.write(block)
    if count != info.file_size:
        raise SystemExit(f"Truncated nested HAP bytes: {info.filename}")
    written = hashlib.sha256()
    with destination.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            written.update(block)
    if destination.stat().st_size != count or written.digest() != digest.digest():
        raise SystemExit(f"Nested HAP extraction mismatch: {info.filename}")
    return count


def inspect_app(path: Path, *, expected: dict[str, object]) -> dict[str, tuple[int, str]]:
    require_file(path)
    try:
        with zipfile.ZipFile(path) as archive, path.open("rb") as stream:
            size = path.stat().st_size
            validate_unsigned_layout(archive, stream, size=size, label=path.name)
            members = archive_members(archive, path.name)
            module_names = [name for name in members if name.lower().endswith((".hap", ".hsp"))]
            if len(module_names) != 1 or not module_names[0].endswith(".hap") or "/" in module_names[0]:
                raise SystemExit(f"APP must contain one root HAP and no HSP: {path.name}")
            entry_name = module_names[0]
            allowed = {entry_name, "pack.info", "pack.res", "pac.json"}
            unexplained = sorted(set(members) - allowed)
            if unexplained:
                raise SystemExit(f"APP contains unexplained or signing members: {', '.join(unexplained[:12])}")
            if "pack.info" not in members:
                raise SystemExit(f"APP has no pack.info: {path.name}")
            pack_res = members.get("pack.res")
            if pack_res is not None and not 0 < pack_res.file_size <= 16 * 1024 * 1024:
                raise SystemExit(f"APP pack.res is empty or oversized: {path.name}")
            pac = members.get("pac.json")
            if pac is not None:
                if not 0 < pac.file_size <= 1024 * 1024:
                    raise SystemExit(f"APP pac.json is empty or oversized: {path.name}")
                try:
                    pac_document = json.loads(archive.read(pac))
                except (UnicodeError, json.JSONDecodeError) as error:
                    raise SystemExit(f"Invalid APP pac.json in {path.name}: {error}") from error
                if not isinstance(pac_document, dict):
                    raise SystemExit(f"APP pac.json is not an object: {path.name}")
            try:
                app_pack = json.loads(archive.read(members["pack.info"]))
            except (UnicodeError, json.JSONDecodeError) as error:
                raise SystemExit(f"Invalid APP pack.info in {path.name}: {error}") from error
            if not isinstance(app_pack, dict):
                raise SystemExit(f"APP pack.info is not an object: {path.name}")
            check_pack_info(app_pack, expected, path.name)

            staging = temp_dir()
            try:
                nested_path = staging / "embedded.hap"
                nested_size = extract_nested_hap(archive, members[entry_name], nested_path)
                with zipfile.ZipFile(nested_path) as nested_archive, nested_path.open("rb") as nested_stream:
                    inner_digests, inner_pack = inspect_hap(
                        nested_archive, nested_stream, size=nested_size,
                        label=f"{path.name}/{entry_name}", expected=expected, require_pack=True)
            finally:
                shutil.rmtree(staging, ignore_errors=True)
            if inner_pack != app_pack:
                raise SystemExit(f"APP pack.info differs from embedded HAP pack.info: {path.name}")
            return {name: value for name, value in inner_digests.items() if name != "pack.info"}
    except zipfile.BadZipFile as error:
        raise SystemExit(f"OHOS package is not a valid ZIP: {path.name}") from error


def require_unsigned_js_profile(path: Path, *, target_sdk: re.Pattern[str]) -> None:
    """Read a JS config file as text; ohos/build-profile.json5 is not strict JSON."""
    require_file(path)
    try:
        text = path.read_text(encoding="utf-8-sig")
    except (OSError, UnicodeError) as error:
        raise SystemExit(f"Cannot read {path.relative_to(ROOT)}: {error}") from error
    if not re.search(r'"signingConfigs"\s*:\s*\[\s*\]', text):
        raise SystemExit(f"OHOS profile must keep the signingConfigs list empty: {path.relative_to(ROOT)}")
    if not re.search(r'"products"\s*:\s*\[', text) or '"signingConfig"' in text:
        raise SystemExit(f"OHOS product build options must not reference a signing config: {path.relative_to(ROOT)}")
    if not target_sdk.search(text):
        raise SystemExit("Expected the source OHOS target SDK 26.0.0")


def required_env(name: str) -> str:
    value = os.environ.get(name, "")
    if not value:
        raise SystemExit(f"Missing required CI provenance value: {name}")
    return value


require_unsigned_js_profile(ROOT / "ohos/build-profile.json5",
                            target_sdk=re.compile(r'"targetSdkVersion"\s*:\s*"26\.0\.0"'))
app_config = read_json(ROOT / "ohos/AppScope/app.json5").get("app")
if not isinstance(app_config, dict):
    raise SystemExit("ohos/AppScope/app.json5 has no app object")

bundle_name = app_config.get("bundleName")
version_name = app_config.get("versionName")
version_code = app_config.get("versionCode")
if not isinstance(bundle_name, str) or not re.fullmatch(r"[A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z][A-Za-z0-9_]*)+", bundle_name):
    raise SystemExit("OHOS app bundleName is invalid")
if not isinstance(version_name, str) or not version_name or type(version_code) is not int or version_code <= 0:
    raise SystemExit("OHOS app version metadata is invalid")
if len(version_name) > 64 or not re.fullmatch(r"[A-Za-z0-9._+-]+", version_name):
    raise SystemExit("OHOS app versionName is not safe for artifact metadata")
expected_identity = {"bundleName": bundle_name, "versionName": version_name, "versionCode": version_code}
target_sdk = "26.0.0"

hap_source = ROOT / "ohos/entry/build/default/outputs/default/entry-default-unsigned.hap"
app_source = ROOT / "ohos/build/outputs/default/ohos-default-unsigned.app"
started_marker = Path(required_env("OHOS_PACKAGE_STARTED"))
if started_marker.is_symlink() or not started_marker.is_file():
    raise SystemExit("OHOS package-start marker is missing or linked")
started_ns = started_marker.stat().st_mtime_ns
for source in (hap_source, app_source):
    require_file(source)
    if source.stat().st_mtime_ns < started_ns:
        raise SystemExit(f"OHOS package is stale; expected output from this run: {source.relative_to(ROOT)}")
with zipfile.ZipFile(hap_source) as hap_archive, hap_source.open("rb") as hap_stream:
    hap_digests, _ = inspect_hap(hap_archive, hap_stream, size=hap_source.stat().st_size,
                                 label=hap_source.name, expected=expected_identity)
hap_members = {name: value for name, value in hap_digests.items() if name != "pack.info"}
app_members = inspect_app(app_source, expected=expected_identity)
if hap_members != app_members:
    raise SystemExit("Standalone HAP and APP embedded HAP payloads differ")

output = ROOT / "build/ci-artifacts/ohos"
output.mkdir(parents=True, exist_ok=False)
hap_name = "azurekiln-shellcat-ohos-arm64-unsigned.hap"
app_name = "azurekiln-shellcat-ohos-arm64-unsigned.app"
shutil.copy2(hap_source, output / hap_name)
shutil.copy2(app_source, output / app_name)

sdk_path = Path(required_env("OHOS_FLUTTER_VERSION_JSON"))
sdk = read_json(sdk_path)
flutter_commit = required_env("OHOS_FLUTTER_COMMIT")
if sdk.get("frameworkRevision") != flutter_commit:
    raise SystemExit("Installed Flutter OHOS revision differs from the pinned commit")
if sdk.get("frameworkVersion") != required_env("OHOS_FLUTTER_VERSION"):
    raise SystemExit("Installed Flutter OHOS version differs from the pinned release")
if sdk.get("dartSdkVersion") != required_env("OHOS_DART_VERSION"):
    raise SystemExit("Installed Dart version differs from the expected OHOS toolchain")

revision = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
lockfile = ROOT / "pubspec.lock"
lock_sha256 = sha256(lockfile)
run_url = f"{required_env('GITHUB_SERVER_URL')}/{required_env('GITHUB_REPOSITORY')}/actions/runs/{required_env('GITHUB_RUN_ID')}"
info = {
    "schema": 1,
    "repository": required_env("GITHUB_REPOSITORY"),
    "checkout_revision": revision,
    "event_revision": required_env("GITHUB_SHA"),
    "event": required_env("GITHUB_EVENT_NAME"),
    "ref": required_env("GITHUB_REF"),
    "run_url": run_url,
    "run_attempt": required_env("GITHUB_RUN_ATTEMPT"),
    "target": "ohos-arm64",
    "bundle_name": bundle_name,
    "version_name": version_name,
    "version_code": version_code,
    "target_sdk": target_sdk,
    "source_version_name": version_name,
    "source_version_code": version_code,
    "flutter_version": sdk["frameworkVersion"],
    "flutter_revision": sdk["frameworkRevision"],
    "dart_version": sdk["dartSdkVersion"],
    "ohos_tools_version": required_env("OHOS_TOOLS_VERSION"),
    "ohos_api_level": required_env("OHOS_API_LEVEL"),
    "node_version": required_env("OHOS_NODE_VERSION"),
    "pubspec_lock_sha256": lock_sha256,
    "signing": "unsigned; no signing credentials used",
    "formal_signing": "Private qflistudio-release only.",
    "packages": {
        hap_name: {"sha256": sha256(output / hap_name), "bytes": (output / hap_name).stat().st_size},
        app_name: {"sha256": sha256(output / app_name), "bytes": (output / app_name).stat().st_size},
    },
}
(output / "BUILD_INFO.json").write_text(json.dumps(info, indent=2, sort_keys=True) + "\n", encoding="utf-8")

checksums = []
for path in sorted(output.iterdir()):
    if path.is_file() and path.name != "SHA256SUMS":
        checksums.append(f"{sha256(path)}  {path.name}")
(output / "SHA256SUMS").write_text("\n".join(checksums) + "\n", encoding="utf-8")
print(f"Packaged unsigned OHOS HAP and APP: {hap_name}, {app_name}", flush=True)
print(f"Source revision: {revision}; workflow run: {run_url}", flush=True)
print(f"Lockfile SHA-256: {lock_sha256}", flush=True)
with open(required_env("GITHUB_STEP_SUMMARY"), "a", encoding="utf-8") as summary:
    summary.write("### Unsigned OHOS HAP and APP\n\n")
    summary.write(f"- Source revision: `{revision}`\n- Workflow run: {run_url}\n")
    summary.write(f"- Flutter OHOS: `{sdk['frameworkVersion']}` (`{sdk['frameworkRevision']}`); Dart `{sdk['dartSdkVersion']}`\n")
    summary.write(f"- HarmonyOS tools/API: `{info['ohos_tools_version']}` / `{info['ohos_api_level']}`\n")
    summary.write(f"- Bundle: `{bundle_name}`; source version `{version_name}` / code `{version_code}`; target SDK: `{target_sdk}`\n")
    summary.write(f"- Packages: `{hap_name}`, `{app_name}`; `BUILD_INFO.json`, `SHA256SUMS`\n")
    summary.write("- Signing: unsigned; production signing belongs to private qflistudio-release.\n")

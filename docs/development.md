# Cloud development and signing

The canonical checkout is `E:/MyNewProjects/AppProjects/azurekiln-shellcat`.
Read and edit source locally; run every build, test, analyzer, dependency install,
and package operation in GitHub Actions. Keep generated artifacts on GitHub.

## CI

`cloud-ci.yml` runs on pull requests, pushes to main and manual dispatches.
It checks tracked-source policy, analyzes and tests the complete Flutter project,
and builds Android, Web, Windows, Linux, macOS and unsigned iOS packages.
Flutter is pinned to 3.41.9, revision
`00b0c91f06209d9e4a41f71b7a512d6eb3b9c694`, with Dart 3.11.5.
Dependency resolution must preserve `pubspec.lock`.
The required aggregate job fails unless all prerequisite jobs succeed.
GitHub artifacts include full platform output, `BUILD_INFO.json` and `SHA256SUMS`.

The Windows test runner provisions the existing SSH fixture's interpreter path
and verifies that both SSH regression cases execute without skips.
The Linux suite reports the existing Windows-only fixture skips explicitly.
`ohos.yml` builds unsigned ARM64 HAP and APP packages using Flutter OHOS
3.41.10-ohos-1.0.1 at `adaf911c35c9136a7d18fc424d714c9ec7724e60`, HarmonyOS
tools 26.0.0.821/API 26, and Node 24.14.1, following `qflistudio-next`.
Its `Required OHOS checks` job is a separate merge gate. PR run `47515503495`
and main run `47520173096` both passed on attempt 1. The main run validated
unsigned HAP and APP at `eb16f79b49a2333cdefe8dd460db2b3401bcd5dc`.
It does not execute `ohosTest` or device/emulator tests.

The workflow supplies `OHOS_PACKAGE_STARTED` and `OHOS_FLUTTER_VERSION_JSON`
under `RUNNER_TEMP`, together with `OHOS_FLUTTER_VERSION`, `OHOS_FLUTTER_COMMIT`,
`OHOS_DART_VERSION`, `OHOS_TOOLS_VERSION`, `OHOS_API_LEVEL` and
`OHOS_NODE_VERSION`. The packager requires fresh unsigned HAP and APP, source
bundle/version identity, ARM64 ELF libraries and matching decoded HAP payloads.
The original native version remains 1.0.1/code 1000100; the Dart package remains
1.0.0+1. Both OHOS build commands explicitly pass the native version read from
`HEAD:ohos/AppScope/app.json5`; otherwise the fork substitutes the Dart version.
The package filenames are `azurekiln-shellcat-ohos-arm64-unsigned.hap`
and `azurekiln-shellcat-ohos-arm64-unsigned.app`.

## Shared certificate contract

Production Android and OHOS signing belongs to the private
`azurekiln2333/qflistudio-release` service, using the same shared signer as
`qflistudio-next`. The public source tree contains no signing material.
The Android application ID remains `com.example.terminax`; the OHOS bundle name
remains `com.azurekiln.terminax`. Repository relocation does not change either ID.
The central product registration is `shellcat`, with OHOS profile secret
`OHOS_PROFILE_SHELLCAT`.

Central registration merged through `qflistudio-release` PR #7 at
`2971c095a06e48028868d94d5337cf0d7b1277a4`. PR run `47499976854` and main run
`47502215455` succeeded. Registration does not provision credentials or prove
the production certificate fingerprint.

A release consumes successful non-PR cloud artifacts for the exact main commit,
according to `.github/release-artifacts.json`. Android CI packages are debug
signed; the private service applies the production signature. OHOS packages
must be unsigned HAP and APP inputs. iOS output remains unsigned and requires
a separate Apple signing service.
Both workflow runs must be attempt 1 at the same current `main` SHA. A PR run
or an older successful main run cannot satisfy the release source contract.

On December 5, 2026 the central repository's Actions secret inventory was empty.
Actual shared signing is blocked on these 11 credentials:

- `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`,
  `ANDROID_KEY_PASSWORD`;
- `OHOS_P12_BASE64`, `OHOS_CERT_BASE64`, `OHOS_KEYSTORE_PASSWORD`,
  `OHOS_KEY_ALIAS`, `OHOS_KEY_PASSWORD`, `OHOS_PROFILE_SHELLCAT`;
- `RELEASE_GH_TOKEN` with source Contents/Actions read access.

The credential owner runs the central `scripts/set-secrets.ps1` uploader.
Local certificate originals must not be read or copied by migration agents.
Certificate equality is established by hosted signature verification and current
signer fingerprints, followed by signed-artifact hashes and provenance receipts.
No production signing or certificate-equality result is claimed before those
receipts exist.

## Historical signing metadata

The initial public commit `53023dc35be256f728f1bdd1a4d986cd985781ef` included
machine signing paths and nonempty encrypted password fields in
`ohos/build-profile.json5`. Commit `c953a0c` removes them from the current tree.
The credential owner must assess and rotate/revoke the exposed signing
credentials. Git history is preserved; current-tree cleanup does not erase the
historical material. This migration does not rewrite public history.

## Migration evidence

See `.trellis/tasks/12-05-github-workspace-migration/` for source inventories,
commit/run evidence, local-only preservation, residual worktrees and Herdr
handoff. Older Trellis tasks retain their actual unfinished statuses.

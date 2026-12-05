# Cloud delivery contract

## Scope and trigger

Applies when changing `.github/workflows/`, packaging scripts, release manifests,
or migration tracking. Repository `AGENTS.md` requires GitHub-hosted validation.
Local work is limited to source editing, text review, Git metadata and file hashes.
Do not execute local syntax checks, analyzers, tests, builds or dependency installs.

## Commands

- Inspect cloud status with `gh run list --repo azurekiln2333/azurekiln-shellcat`.
- Inspect failures with `gh run view <run-id> --log-failed`.
- The hosted verification jobs run `flutter analyze` and the complete test suite.
- Hosted packaging runs `.github/scripts/package-artifact.py` with `BUILD_TARGET`.
- Read source before changing workflow or package behavior; no local dry runs.

## Contracts

- Official Flutter: 3.41.9, commit `00b0c91f06209d9e4a41f71b7a512d6eb3b9c694`,
  Dart 3.11.5. Warm up with `flutter --version` before capturing machine JSON.
- Dependency resolution enforces the committed lock. Do not change app metadata
  or dependencies merely to satisfy a different SDK.
- Windows uses the existing fake-SSH Python fixture and Paramiko 3.5.1. Both
  named SSH cases and the entire suite must succeed without skips on Windows.
- `BUILD_INFO.json` records checkout revision, event revision, SDK, lock hash,
  signing state and run URL. `SHA256SUMS` covers staged artifact files.
- Android output is debug signed. iOS output is unsigned. Production Android and
  OHOS signing belongs to private `qflistudio-release`, with shared QFLI keys.
- Release acquisition reads `.github/release-artifacts.json` from the current
  `main` SHA. Every selected workflow must succeed at that SHA in a non-PR run,
  attempt 1. Manifest file globs match artifact-relative paths, including root files.
- OHOS uses fork `3.41.10-ohos-1.0.1` at
  `adaf911c35c9136a7d18fc424d714c9ec7724e60`. Both `flutter build hap` and
  `flutter build app` must pass native `--build-name` and `--build-number`
  read from `git show HEAD:ohos/AppScope/app.json5`. Without these arguments,
  the fork overwrites native 1.0.1/1000100 with pubspec 1.0.0+1. Read the
  committed source because a preceding build can modify the working copy.
- Keep Trellis 0.6.17, `.developer`, durable tasks/specs/journals and portable
  `.agents`, `.claude`, `.codex`, `.pi` assets tracked. Exclude runtime state,
  sessions, credentials, caches and generated build outputs.
- `ohos/entry/src/main/resources/rawfile/buildinfo.json5` is a deliberate original
  static-resource exception; preserve it. Four `.workbuddy-ai/tools` files are
  actual helper source and must remain tracked.

## Validation and errors

| Condition | Required result |
| --- | --- |
| Wrong SDK revision, Dart version or modified dependency lock | Fail workflow |
| Missing executable, Flutter framework or desktop asset manifest | Fail packaging |
| Windows SSH test skipped or complete suite unsuccessful | Fail verification |
| Android dependency download transient network failure | At most 3 attempts, 30/60-second backoff |
| App compilation or test failure | Fail; never treat as download retry |
| Missing production credentials | Leave signing blocked; do not invent signer proof |
| Any PR workflow fails | Do not merge |

## Good, base and bad cases

- Good: exact SDK, unchanged lock, full green PR and main runs, complete packages
  retained only on GitHub, clean synchronized clones with matching Git trees.
- Base: unsigned cloud outputs are valid development artifacts; production
  signing remains separately blocked until hosted signer verification succeeds.
- Bad: copying local build output into Git, declaring successful packaging a
  device test, or calling a configured signer proof of certificate equality.

## Required hosted assertions

Source policy must verify portable integration entry points and reject tracked
runtime/credential/build paths. Verification must analyze and test the complete
project. Packaging must require iOS Flutter/App frameworks and desktop assets.
Compare current SHA and all workflow conclusions after every final push.

## Wrong versus correct

Wrong: capture `flutter --version --machine` on a fresh Windows SDK immediately;
bootstrap output can contaminate JSON. Correct: run `flutter --version` first,
then capture machine JSON and retain strict parsing.

Wrong: infer an iOS signing failure from Flutter's generic Development Team
fallback. Correct: retain verbose build logs and diagnose the underlying error;
unsigned iOS uses `CODE_SIGNING_ALLOWED=NO`, `CODE_SIGNING_REQUIRED=NO` and
`--no-codesign` without changing project signing identities.

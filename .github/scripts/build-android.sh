#!/usr/bin/env bash
# Retry the unchanged APK build only for transient Gradle download failures.
# Reference: qflistudio-next app-installers.yml at
# 972bbf25dcdd32b64abebbfeb48674fac63822d6 (Android build step).
set -euo pipefail

if [[ "${GITHUB_ACTIONS:-}" != true || "${RUNNER_ENVIRONMENT:-}" != github-hosted ]]; then
  echo 'Android builds must run on a GitHub-hosted runner.' >&2
  exit 1
fi
if [[ -z "${RUNNER_TEMP:-}" || ! -d "$RUNNER_TEMP" ]]; then
  echo 'A runner-owned temporary directory is required for build evidence.' >&2
  exit 1
fi

cd "$(dirname "${BASH_SOURCE[0]}")/../.."
combined_log="$RUNNER_TEMP/build-android.log"
: > "$combined_log"

log() {
  printf '%s\n' "$*" | tee -a "$combined_log"
}

# Require both a failed dependency fetch and a transient network diagnosis.
# A general compiler/configuration error is not a reason to retry the build.
download_error='Could not (GET|HEAD|download|get resource)|Gradle threw an error while downloading artifacts'
network_error='Received status code (429|502|503|504)|Read timed out|Connection (reset|timed out)|Temporary failure in name resolution|UnknownHostException|ConnectException'

for attempt in 1 2 3; do
  attempt_log="$RUNNER_TEMP/build-android-attempt-$attempt.log"
  : > "$attempt_log"
  log "Android APK build attempt $attempt/3"

  set +e
  flutter build apk --release --no-pub 2>&1 | tee -a "$attempt_log" "$combined_log"
  pipeline_status=("${PIPESTATUS[@]}")
  set -e
  status="${pipeline_status[0]}"
  if [[ "${pipeline_status[1]}" -ne 0 ]]; then
    echo 'Failed to preserve Android build evidence.' >&2
    exit "${pipeline_status[1]}"
  fi
  if [[ "$status" -eq 0 ]]; then
    log "Android APK build succeeded on attempt $attempt."
    exit 0
  fi
  if [[ "$status" -eq 130 || "$status" -eq 143 ]]; then
    exit "$status"
  fi
  if [[ "$attempt" -eq 3 ]]; then
    log "::error::Android build failed after $attempt attempts."
    exit "$status"
  fi
  if ! grep -Eiq "$download_error" "$attempt_log" || ! grep -Eiq "$network_error" "$attempt_log"; then
    log '::error::Android build failed without a retryable Gradle download error.'
    exit "$status"
  fi

  delay=$((attempt * 30))
  log "::warning::Transient Gradle download failure; retrying in ${delay}s."
  sleep "$delay"
done

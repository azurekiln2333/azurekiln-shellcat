#!/bin/bash
# Download the HarmonyOS command-line tools from the public ErBWs/ohos-sdk
# release and export the SDK paths. Vendored from ErBWs/setup-ohos (MIT) at
# 4dbb63025116eb6165ceac58a4bf47cbdc5ac721 through qflistudio-next
# 972bbf25dcdd32b64abebbfeb48674fac63822d6; no in-action cache step.

set -euo pipefail

if [ "${RUNNER_ENVIRONMENT:-}" != "github-hosted" ]; then
    echo "::error::The HarmonyOS command-line tools are installed only on GitHub-hosted runners."
    exit 1
fi

if [ "${RUNNER_OS:-}" != "Linux" ] || [ "${RUNNER_ARCH:-}" != "X64" ]; then
    echo "::error::This action supports Linux AMD64 runners only; got $RUNNER_OS/$RUNNER_ARCH."
    exit 1
fi
FILENAME=ohos-sdk-linux-amd64.tar.gz

VERSION=""
while getopts 'v:' OPTION; do
    case "$OPTION" in
    v) VERSION="$OPTARG" ;;
    *)
        echo "Usage: setup.sh -v <version>" >&2
        exit 1
        ;;
    esac
done
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "::error::Invalid HarmonyOS command-line tools version: '$VERSION'"
    exit 1
fi

WORK_DIR="$HOME/ohos-sdk"

download_sdk() {
    mkdir -p "$WORK_DIR"
    cd "$WORK_DIR"

    # Release assets are split into .aa/.ab parts; reassemble and verify them.
    gh release download "$VERSION" -p "$FILENAME.*" -R ErBWs/ohos-sdk
    cat "$FILENAME.aa" "$FILENAME.ab" > "$FILENAME"
    if ! sha256sum -c "$FILENAME.sha256"; then
        echo "::error::Checksum verification failed for $FILENAME."
        exit 1
    fi

    echo "Extracting the HarmonyOS command-line tools..."
    tar -xzf "$FILENAME"
    rm "$FILENAME".*
}

OHPM_CHECK_PATH="$WORK_DIR/command-line-tools/bin/ohpm"
NODE_PATH="$WORK_DIR/command-line-tools/tool/node/bin"
if [ ! -f "$OHPM_CHECK_PATH" ]; then
    download_sdk
fi

TOOL_PATH="$WORK_DIR/command-line-tools/bin"
HOS_SDK_HOME="$WORK_DIR/command-line-tools/sdk"

if [ ! -f "$HOS_SDK_HOME/default/sdk-pkg.json" ]; then
    echo "::error::The tools are missing $HOS_SDK_HOME/default/sdk-pkg.json"
    exit 1
fi
cd "$HOS_SDK_HOME/default"
SDK_VERSION="$(jq -r '.data | .version' < sdk-pkg.json)"
API_VERSION="$(jq -r '.data | .apiVersion' < sdk-pkg.json)"
if [ -z "$SDK_VERSION" ] || [ "$SDK_VERSION" = null ] || [ -z "$API_VERSION" ] || [ "$API_VERSION" = null ]; then
    echo "::error::sdk-pkg.json does not declare a usable version/apiVersion"
    exit 1
fi

echo "sdk-version=$SDK_VERSION" >> "$GITHUB_OUTPUT"
echo "api-version=$API_VERSION" >> "$GITHUB_OUTPUT"

echo "$TOOL_PATH" >> "$GITHUB_PATH"
echo "$NODE_PATH" >> "$GITHUB_PATH"

# Flutter's OHOS tool resolves the SDK from HOS_SDK_HOME.
echo "HOS_SDK_HOME=$HOS_SDK_HOME" >> "$GITHUB_ENV"
# The OpenHarmony LLVM tools live under the NDK root, not the tools SDK root.
echo "OHOS_NDK_HOME=$HOS_SDK_HOME/default/openharmony" >> "$GITHUB_ENV"
# Hvigor reads the SDK location from DEVECO_SDK_HOME; the caller also exports it.
echo "DEVECO_SDK_HOME=$HOS_SDK_HOME" >> "$GITHUB_ENV"

echo "Installed HarmonyOS command-line tools $VERSION: SDK $SDK_VERSION, API $API_VERSION"

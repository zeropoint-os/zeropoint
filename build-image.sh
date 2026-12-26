#!/bin/bash
set -euo pipefail

# Build a bootable ZeroPoint x86_64 image from an immutable agent release.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD_DIR="$SCRIPT_DIR/.build"
AGENT_VERSION="${ZEROPOINT_AGENT_VERSION:-3.0.1}"
AGENT_WHEEL="zeropoint_agent-${AGENT_VERSION}-py3-none-any.whl"
AGENT_RELEASE_URL="${ZEROPOINT_AGENT_RELEASE_URL:-https://github.com/zeropoint-os/zeropoint-agent/releases/download/v${AGENT_VERSION}/${AGENT_WHEEL}}"
AGENT_SHA256="${ZEROPOINT_AGENT_SHA256:-94d2fe70ab44fc9ed86adbc7ed6f9396cadac9b74fbdc869af7151e2c124bf66}"
AGENT_WHEEL_PATH="$BUILD_DIR/zeropoint-agent/$AGENT_WHEEL"
# Development builds may supply a locally built wheel instead of downloading.
AGENT_LOCAL_WHEEL="${ZEROPOINT_AGENT_WHEEL:-}"
if [ -n "$AGENT_LOCAL_WHEEL" ]; then
    AGENT_RELEASE_URL="file://$(realpath "$AGENT_LOCAL_WHEEL")"
fi

if [ "$AGENT_SHA256" = "PENDING_RELEASE_SHA256" ]; then
    echo "ERROR: build-image.sh has not been pinned to the released agent wheel checksum" >&2
    exit 1
fi

if [ -n "$AGENT_LOCAL_WHEEL" ] && [ -z "${ZEROPOINT_AGENT_SHA256:-}" ]; then
    echo "ERROR: ZEROPOINT_AGENT_SHA256 must be set when ZEROPOINT_AGENT_WHEEL is used" >&2
    exit 1
fi

rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR/zeropoint-agent"

if [ -n "$AGENT_LOCAL_WHEEL" ]; then
    cp "$AGENT_LOCAL_WHEEL" "$AGENT_WHEEL_PATH"
else
    curl --fail --location --retry 3 --output "$AGENT_WHEEL_PATH" "$AGENT_RELEASE_URL"
fi
printf '%s  %s\n' "$AGENT_SHA256" "$AGENT_WHEEL_PATH" | sha256sum --check --status

{
    echo "version=$AGENT_VERSION"
    echo "url=$AGENT_RELEASE_URL"
    echo "sha256=$AGENT_SHA256"
} > "$BUILD_DIR/zeropoint-agent/RELEASE.txt"

echo "=== ZeroPoint Agent release ==="
cat "$BUILD_DIR/zeropoint-agent/RELEASE.txt"

echo "=== Generating ZeroPoint boot services ==="
cd "$SCRIPT_DIR"
python3 generate-unit-files.py

echo "=== Building image with pimod ==="
sudo /usr/src/pimod/pimod.sh ./images/Amd64-Debian.Pifile
IMAGE="$SCRIPT_DIR/images/Amd64-Debian.img"

echo "=== Assigning per-image root identity ==="
sudo ./finalize-image.sh "$IMAGE"

echo "=== Checking image ==="
sudo ./tests/check-image.sh "$IMAGE"

echo "=== Build complete ==="
echo "$IMAGE"

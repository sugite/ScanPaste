#!/bin/bash

set -euo pipefail

usage() {
  echo "Usage: $0 <version> [output-directory]" >&2
  echo "Example: $0 1.0.0 dist" >&2
}

if [[ $# -lt 1 || $# -gt 2 ]]; then
  usage
  exit 64
fi

VERSION="${1#v}"
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "Invalid version: $1" >&2
  usage
  exit 64
fi

BUILD_NUMBER="${BUILD_NUMBER:-1}"
if [[ ! "$BUILD_NUMBER" =~ ^[1-9][0-9]*$ ]]; then
  echo "BUILD_NUMBER must be a positive integer." >&2
  exit 64
fi

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPOSITORY_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
OUTPUT_DIRECTORY="${2:-$REPOSITORY_ROOT/dist}"
mkdir -p "$OUTPUT_DIRECTORY"
OUTPUT_DIRECTORY="$(cd "$OUTPUT_DIRECTORY" && pwd)"

TEMPORARY_ROOT="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"
DERIVED_DATA="$TEMPORARY_ROOT/ScanPasteReleaseDerived-$VERSION"
APP_PATH="$DERIVED_DATA/Build/Products/Release/ScanPaste.app"
ARCHIVE_NAME="ScanPaste-$VERSION-macOS.zip"
CHECKSUM_NAME="$ARCHIVE_NAME.sha256"
ARCHIVE_PATH="$OUTPUT_DIRECTORY/$ARCHIVE_NAME"
CHECKSUM_PATH="$OUTPUT_DIRECTORY/$CHECKSUM_NAME"

echo "Building ScanPaste $VERSION (build $BUILD_NUMBER)..."
xcodebuild \
  -project "$REPOSITORY_ROOT/ScanPaste.xcodeproj" \
  -scheme ScanPaste \
  -configuration Release \
  -destination 'generic/platform=macOS' \
  -derivedDataPath "$DERIVED_DATA" \
  MARKETING_VERSION="$VERSION" \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
  CODE_SIGNING_ALLOWED=NO \
  CLANG_ENABLE_CODE_COVERAGE=NO \
  CLANG_COVERAGE_MAPPING=NO \
  GCC_INSTRUMENT_PROGRAM_FLOW_ARCS=NO \
  build

if [[ ! -d "$APP_PATH" ]]; then
  echo "Build succeeded but ScanPaste.app was not found at $APP_PATH" >&2
  exit 1
fi

ACTUAL_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_PATH/Contents/Info.plist")"
if [[ "$ACTUAL_VERSION" != "$VERSION" ]]; then
  echo "Built app version $ACTUAL_VERSION does not match requested version $VERSION" >&2
  exit 1
fi

rm -f "$ARCHIVE_PATH" "$CHECKSUM_PATH"
ditto -c -k --sequesterRsrc --keepParent "$APP_PATH" "$ARCHIVE_PATH"
(
  cd "$OUTPUT_DIRECTORY"
  shasum -a 256 "$ARCHIVE_NAME" > "$CHECKSUM_NAME"
)

ARCHITECTURES="$(lipo -archs "$APP_PATH/Contents/MacOS/ScanPaste")"
echo "Created $ARCHIVE_PATH"
echo "Created $CHECKSUM_PATH"
echo "Architectures: $ARCHITECTURES"

if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  {
    echo "archive_path=$ARCHIVE_PATH"
    echo "archive_name=$ARCHIVE_NAME"
    echo "checksum_path=$CHECKSUM_PATH"
    echo "checksum_name=$CHECKSUM_NAME"
  } >> "$GITHUB_OUTPUT"
fi

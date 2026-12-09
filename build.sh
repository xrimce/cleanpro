#!/bin/bash
set -euo pipefail
BASE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
if [ "$(uname -s)" != Darwin ]; then
  echo "ERROR: Building the dylib requires macOS and Xcode command-line tools." >&2
  exit 1
fi
BUILD_DIR=$(mktemp -d "$BASE/.paravirtfix-build.XXXXXX")
trap 'rm -rf "$BUILD_DIR"' EXIT

# Updater helpers can require arm64e even when Roblox itself uses arm64.
xcrun clang -arch arm64 -arch arm64e -std=c11 -Wall -Wextra -Werror \
  -dynamiclib "$BASE/paravirtfix.m" -lobjc \
  -install_name '@rpath/libparavirtfix.dylib' -o "$BUILD_DIR/libparavirtfix.dylib"
codesign --force --sign - "$BUILD_DIR/libparavirtfix.dylib"
codesign --verify --strict "$BUILD_DIR/libparavirtfix.dylib"
ARCHES=$(lipo -archs "$BUILD_DIR/libparavirtfix.dylib")
for ARCH in arm64 arm64e; do
  case " $ARCHES " in
    *" $ARCH "*) ;;
    *) printf 'ERROR: Built dylib is missing %s (found: %s)\n' "$ARCH" "$ARCHES" >&2; exit 1 ;;
  esac
done

# Publish only a signed, verified build; preserve the previous dylib on failure.
mv -f "$BUILD_DIR/libparavirtfix.dylib" "$BASE/libparavirtfix.dylib"
printf 'Built and verified arm64 + arm64e: %s\n' "$BASE/libparavirtfix.dylib"

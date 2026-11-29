#!/usr/bin/env bash
# Builds the release APKs and leaves only the named ones behind.
#
# `flutter build apk` always copies its output to app-<abi>-<mode>.apk, and it
# fails the build if those copies are missing — so the renaming cannot happen
# inside Gradle. This runs the build, then drops Flutter's copies and prints
# what is left: ToraScan-<version>-<abi>.apk, version taken from pubspec.yaml.
#
# Extra arguments go straight to flutter, e.g.
#   tool/build_apk.sh --obfuscate --split-debug-info=build/symbols
set -euo pipefail

cd "$(dirname "$0")/.."

flutter build apk --release --split-per-abi "$@"

out="build/app/outputs/flutter-apk"
find "$out" -maxdepth 1 -type f \
    \( -name 'app-*.apk' -o -name 'app-*.apk.sha1' \) -delete

echo
echo "Release APKs:"
ls -1 "$out"/*.apk

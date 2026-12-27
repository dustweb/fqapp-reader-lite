#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ "$(uname -s)" != Darwin ]]; then echo 'macOS with Xcode is required.' >&2; exit 1; fi
version="$(sed -n 's/^version:[[:space:]]*//p' "$ROOT/pubspec.yaml" | tr -d '\r')"
if [[ "$version" != '1.0.208+224' ]]; then
  echo "No verified iOS archives for App version $version" >&2; exit 1
fi
core="$ROOT/prebuilt/core"
# SHA256 pinned for core-v1.0.208+224 at 9dd9875bd6bb0d267efaf425867df211c096b7fb; verified from novel-core Release metadata.
(
  cd "$core"
  shasum -a 256 -c <<'SUMS'
49461f2b606da2d893e3e6d2c986b1f028b4d4c09dea614f124f47b103962ecd  fqapi_core-1.0.208+224-ios-arm64.a
8df4f34b683f9a90735de507d6777073f39469811adabf8915a3698b85b2f7fc  fqapi_core-1.0.208+224-ios-sim-arm64.a
66d67125713cfcb916a19121a3a0b91d5dfaad56d21768731b35a9f2480aad86  fqapi_core-1.0.208+224-ios-sim-x86_64.a
SUMS
)
device="$core/fqapi_core-$version-ios-arm64.a"
sim_arm="$core/fqapi_core-$version-ios-sim-arm64.a"
sim_intel="$core/fqapi_core-$version-ios-sim-x86_64.a"
xcrun lipo "$device" -verify_arch arm64
xcrun lipo "$sim_arm" -verify_arch arm64
xcrun lipo "$sim_intel" -verify_arch x86_64
mkdir -p "$ROOT/ios/Frameworks/iphoneos" "$ROOT/ios/Frameworks/iphonesimulator"
cp "$device" "$ROOT/ios/Frameworks/iphoneos/libfqapi_core.a"
# Only simulator slices may share a fat archive; device arm64 has a different platform.
sim_library="$ROOT/ios/Frameworks/iphonesimulator/libfqapi_core.a"
xcrun lipo -create "$sim_arm" "$sim_intel" -output "$sim_library"
# Xcode 27's lipo can interpret a second architecture as another input file.
for arch in arm64 x86_64; do
  xcrun lipo "$sim_library" -verify_arch "$arch" || {
    echo "Failed to verify $arch in $sim_library" >&2
    exit 1
  }
done

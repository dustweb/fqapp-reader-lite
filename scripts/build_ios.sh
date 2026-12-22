#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

target="${1:-all}"
case "$target" in
  all|device|simulator) ;;
  *)
    echo "Usage: $0 [device|simulator|all]" >&2
    exit 2
    ;;
esac

bash scripts/prepare_ios_core.sh

revision="$(git rev-parse HEAD 2>/dev/null || true)"
build_channel="${FQAPP_BUILD_CHANNEL:-local}"
build_sha="${FQAPP_BUILD_SHA:-$revision}"

if [[ "$target" == "all" || "$target" == "device" ]]; then
  node scripts/build_plugin_host.cjs --ios-device --out="$ROOT/ios/Frameworks/iphoneos/libfq_plugin_host.a"
  flutter build ios --release --no-codesign --no-pub \
    --dart-define="FQAPP_BUILD_CHANNEL=$build_channel" \
    --dart-define="FQAPP_BUILD_SHA=$build_sha" \
    --dart-define="FQAPP_VPS_HMAC_SECRET=${FQAPP_VPS_HMAC_SECRET:-}"
  app="$ROOT/build/ios/iphoneos/Runner.app"
  executable="$app/Runner"
  xcrun lipo "$executable" -verify_arch arm64
  if codesign -d "$app" 2>/dev/null; then
    echo 'Expected an unsigned device application' >&2; exit 1
  fi
  for symbol in frb_get_rust_content_hash frb_init_frb_dart_api_dl fq_desktop_media_open fq_plugin_inspect_zip fq_plugin_load fq_plugin_invoke; do
    xcrun nm -gU "$executable" | awk '{print $NF}' | grep -Fx "_$symbol"
  done
  mkdir -p dist
  version="$(sed -n 's/^version:[[:space:]]*//p' pubspec.yaml | tr -d '\r')"
  ipa="$ROOT/dist/fqapp-$version-ios-unsigned.ipa"
  package="$(mktemp -d "${TMPDIR:-/tmp}/fqapp-ipa.XXXXXX")"
  trap 'rm -rf "$package"' EXIT
  mkdir "$package/Payload"
  ditto "$app" "$package/Payload/Runner.app"
  (cd "$package" && zip -qry "$ipa" Payload)
  (cd dist && shasum -a 256 "$(basename "$ipa")" > "$(basename "$ipa").sha256")
fi

if [[ "$target" == "all" || "$target" == "simulator" ]]; then
  node scripts/build_plugin_host.cjs --ios-simulator --out="$ROOT/ios/Frameworks/iphonesimulator/libfq_plugin_host.a"
  flutter build ios --simulator --debug --no-codesign --no-pub \
    --dart-define="FQAPP_BUILD_CHANNEL=$build_channel" \
    --dart-define="FQAPP_BUILD_SHA=$build_sha" \
    --dart-define="FQAPP_VPS_HMAC_SECRET=${FQAPP_VPS_HMAC_SECRET:-}"
  sim_app="$ROOT/build/ios/iphonesimulator/Runner.app"
  sim_bins=("$sim_app/Runner")
  if [[ -f "$sim_app/Runner.debug.dylib" ]]; then
    sim_bins+=("$sim_app/Runner.debug.dylib")
  fi
  for symbol in fq_plugin_inspect_zip fq_plugin_load fq_plugin_invoke; do
    xcrun nm -gU "${sim_bins[@]}" | awk '{print $NF}' | grep -Fx "_$symbol"
  done
fi

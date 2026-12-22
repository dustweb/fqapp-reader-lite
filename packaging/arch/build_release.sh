#!/usr/bin/env bash
# Build from a clean checkout; prefer a neutral source/SDK/pub-cache directory.
set -euo pipefail
root=$(pwd -P)
revision=${FQAPP_SOURCE_REVISION:-}
if [[ $(git rev-parse --show-toplevel 2>/dev/null || true) == "$root" ]]; then
  revision=$(git rev-parse HEAD)
  python packaging/arch/check_source.py "$root"
fi
[[ $revision =~ ^[0-9a-f]{40}$ ]] || { echo "Missing source revision" >&2; exit 2; }
: "${FLUTTER_ROOT:?Set FLUTTER_ROOT}"
: "${PUB_CACHE:?Set an isolated PUB_CACHE}"
maps=$(python - "$root" "$HOME" <<'PY'
import shlex, sys
print(shlex.join([f'-ffile-prefix-map={sys.argv[1]}=/usr/src/fqapp',
                  f'-ffile-prefix-map={sys.argv[2]}=/usr/src/build-home']))
PY
)
export CFLAGS="${CFLAGS:-} $maps"
export CXXFLAGS="${CXXFLAGS:-} $maps"
export CMAKE_TOOLCHAIN_FILE="$root/packaging/arch/toolchain.cmake"
flutter build linux --release --no-pub -t lib/main.dart \
  --dart-define="FQAPP_BUILD_CHANNEL=${FQAPP_BUILD_CHANNEL:-experimental}" \
  --dart-define="FQAPP_BUILD_SHA=$revision" \
  --dart-define="FQAPP_VPS_HMAC_SECRET=${FQAPP_VPS_HMAC_SECRET:-}"
# Provenance marker only after a successful build, never copied from old caches.
if [[ -n $revision ]]; then printf '%s\n' "$revision" > build/linux/x64/release/bundle/source-commit.txt; fi

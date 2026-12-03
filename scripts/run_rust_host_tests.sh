#!/usr/bin/env bash
# Run the existing Dart -> FRB -> core checks against the checked-in release.
# Requests and persistence remain local to the test's temporary runtime.
set -euo pipefail
if [ "$#" -ne 0 ]; then echo "Usage: $0 (no arguments)" >&2; exit 2; fi
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_DIR="$(dirname "$SCRIPT_DIR")"
FQAPP_RUST_HOST_LIB="$(node "$SCRIPT_DIR/prepare_core.cjs" --host-library)"
export FQAPP_RUST_HOST_LIB
echo "==> checked-in precompiled host core: $FQAPP_RUST_HOST_LIB"
( cd "$APP_DIR" && flutter test --no-pub test/rust_host_integration_test.dart )

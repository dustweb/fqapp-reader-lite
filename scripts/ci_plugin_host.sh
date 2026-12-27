#!/usr/bin/env bash
# Run the locked plugin build while Actions installs Flutter on this runner.
# The matching wait step must succeed before packaging can proceed.
set -euo pipefail

state="${RUNNER_TEMP:?}/ci-plugin-host"
case "${1:-}" in
  android)
    targets=(aarch64-linux-android armv7-linux-androideabi x86_64-linux-android)
    args=(--android)
    ;;
  macos)
    targets=(aarch64-apple-darwin x86_64-apple-darwin)
    args=(--macos "--out=$state")
    ;;
  ios-device|ios-simulator)
    target=aarch64-apple-ios
    if [[ $1 == ios-simulator ]]; then target+=-sim; fi
    targets=("$target")
    # build_ios.sh stages the final archive using the same locked target.
    args=("--$1" "--out=$state/host.a")
    ;;
  wait)
    test -d "$state"
    while [[ ! -f "$state/status" ]]; do
      if (( SECONDS >= 540 )); then
        cat "$state/build.log" >&2
        echo 'Timed out waiting for plugin compilation' >&2
        exit 1
      fi
      sleep 1
    done
    cat "$state/build.log"
    test "$(cat "$state/status")" = 0
    exit 0
    ;;
  *) echo 'Usage: ci_plugin_host.sh android|macos|ios-device|ios-simulator|wait' >&2; exit 2 ;;
esac

# Refuse stale state. Publish the exit code atomically, even on tool failure.
mkdir "$state"
(
  trap 'echo $? > "$state/status.tmp"; mv "$state/status.tmp" "$state/status"' EXIT
  rustup target add "${targets[@]}"
  node scripts/build_plugin_host.cjs "${args[@]}"
) </dev/null >"$state/build.log" 2>&1 &

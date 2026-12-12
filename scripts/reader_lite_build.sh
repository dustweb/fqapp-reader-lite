#!/usr/bin/env bash
# Use normal Gradle resolution first. Retry only a Maven Central rate limit.
set -euo pipefail
args=(build apk --release --target-platform android-arm,android-arm64 --split-per-abi "$@")
log=$(mktemp)
init=''
cleanup() {
  rm -f "$log"
  if [[ -n "$init" ]]; then rm -f "$init"; fi
}
trap cleanup EXIT
if flutter "${args[@]}" 2>&1 | tee "$log"; then
  exit 0
else
  status=$?
fi
if ! grep -Eiq 'repo\.maven\.apache\.org.*(429 |Too Many Requests)' "$log"; then
  exit "$status"
fi

echo '::warning::Maven Central rate limited this runner. Retrying with the Google-hosted Central mirror.'
init_dir="${GRADLE_USER_HOME:-$HOME/.gradle}/init.d"
mkdir -p "$init_dir"
init=$(mktemp "$init_dir/reader-lite-XXXXXXXX.gradle")
cat > "$init" <<'GRADLE'
def centralMirror = 'https://maven-central.storage-download.googleapis.com/maven2/'
beforeSettings { settings ->
    // Flutter's included Gradle build resolves Kotlin via the plugin portal,
    // independently of android/settings.gradle.kts.
    settings.pluginManagement.repositories.maven { url = centralMirror }
    if (settings.settingsDir.name == 'gradle') {
        settings.pluginManagement.repositories.gradlePluginPortal()
        settings.dependencyResolutionManagement.repositories.maven { url = centralMirror }
    }
}
beforeProject { p ->
    p.buildscript.repositories.maven { url = centralMirror }
    if (p.rootDir.name == 'android' && p == p.rootProject) {
        p.allprojects { sub ->
            sub.repositories.maven { url = centralMirror }
        }
    }
}
GRADLE
sleep 15
flutter "${args[@]}"

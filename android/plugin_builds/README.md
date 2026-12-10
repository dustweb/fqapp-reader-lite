# AGP 9 build adapters

The app uses AGP 9's public DSL and built-in Kotlin. The locked
`package_info_plus 9.0.1` and `wakelock_plus 1.5.2` still apply the external
Kotlin plugin and configure its removed `android.kotlinOptions` extension.
These two build scripts retain their Android settings while using built-in
Kotlin and `kotlin.compilerOptions`. Android source files and all other
platforms continue to come from the unchanged locked packages.

`android/settings.gradle.kts` selects these adapter projects after Flutter
includes the plugins. It checks each package version and supplies the original
Android source directory; each adapter redirects every Android source set to
that directory with the public `AndroidSourceSet.setRoot` API. This works even
when the app and Pub cache are on different Windows drives. Nothing writes to
the shared Pub cache. The vendored `flutter_tts` build is migrated in place.
Both AGP opt-ins are explicitly `true` in `gradle.properties`: omitting them
lets Flutter 3.50's automatic migrators add the old `false` values again.

Upgrading the upstream packages to their current releases also upgrades
`win32` to 6.x, which conflicts with the existing secure-storage Windows
implementation. Keep that separate migration out of this build fix. Remove an
adapter once its locked upstream build supports built-in Kotlin, after checking
the upstream Android settings and building the app again.

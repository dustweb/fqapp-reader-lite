# iOS core status

`core-v1.0.207+212` supplies Android, Windows, Linux and macOS binaries only.
It does **not** contain an iOS device or simulator static library. iOS builds
therefore stop with an explicit error before the Flutter build phase.

This public repository no longer contains core source or a Rust build path.
Installing a Rust toolchain cannot resolve the missing iOS artifact. iOS
support requires a separately approved private-core build and distribution
plan; do not substitute a macOS library (its Mach-O platform differs).

`ios/Flutter/Core.xcconfig` retains the static-link consumption settings for
that future decision. It does not fetch or build a library and does not claim
that iOS is supported by the current precompiled release.

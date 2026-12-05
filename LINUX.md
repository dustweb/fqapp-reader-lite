# novel-sound on Linux / Arch x86_64 (experimental)

The package is still named `fqapp`. Binary, application ID, data paths and
keyring identity remain fqapp/com.fqapp.fqapp for compatibility. This is an
experimental upstream package, not a formal release. Linux video remains gated;
accounts/WebKit/Java are outside this work.

## Build one revision

Use an Arch x86_64 environment, official Flutter 3.50.0
(framework ab2912035e160d9cad6306df307576da6128ebdb),
base-devel, clang, cmake, ninja, pkgconf, gtk3, libsecret, mpv, libspeechd,
python, patchelf, desktop-file-utils, zstd, git and Node.js 22. See
[dependency contract](packaging/arch/DEPENDENCIES.md) for runtime consumers.
Prepare locked dependencies once, then build offline:

```bash
export FLUTTER_ROOT=/path/to/flutter
export PUB_CACHE=/path/to/private/pub-cache
export PATH="$FLUTTER_ROOT/bin:$PATH"
flutter precache --linux
flutter pub get --enforce-lockfile
# Commit source changes first; do not restore unrelated changes to pass this gate.
bash scripts/build_linux_package.sh '/var/tmp/novel sound candidate' HEAD
```

The core is the checked-in Linux x86_64 binary in `prebuilt/core/`; Rust and
private repository access are not required. CMake directly
installs it as `lib/libfqapi_core.so` in the bundle.

The new output directory must be outside the checkout and must not exist.
Tracked modifications and untracked/ignored build inputs are rejected.
The script exports HEAD with git archive into a new directory, builds explicitly
`lib/main.dart`, checks all bundle ELF dependencies and retains the whole layout.
It never accepts a prebuilt bundle or a caller-supplied provenance marker.
The source archive, source-PKGBUILD, package recipe, bundle, package,
SHA256SUMS, ELF report and build-manifest bind the artifacts to that revision.
Checksums identify artifacts, not a trusted signature. Dependencies come from
prepared locked caches; this is repeatable construction, not a claim of
bit-for-bit reproducibility across hosts. The manifest records installed Arch
packages and exact SDK; CI uses a dated Arch snapshot and pinned image/actions.

`makepkg --nodeps` only packages a prepared payload, without host installation.
It does not establish clean-machine dependency satisfaction. To rebuild the
source archive, copy source-PKGBUILD to PKGBUILD beside fqapp-source.tar.zst in a
new directory and run `makepkg` with the same toolchain and prepared caches.

## Install, upgrade, remove

In an Arch test environment with working signed repositories:

```bash
sudo pacman -U /absolute/path/fqapp-1.0.201-1-x86_64.pkg.tar.zst
fqapp
# Upgrade with the newly generated package (same command).
sudo pacman -U /absolute/path/new/fqapp-1.0.201-1-x86_64.pkg.tar.zst
sudo pacman -R fqapp
```

Never run fqapp with sudo. Start your own graphical/D-Bus session with an
unlocked Secret Service provider. Install/configure Speech Dispatcher and voices
if using system speech. Installation does not start services or alter profiles.
Uninstall removes packaged files only, preserving Documents/Hive, application
support, caches, imported books and keyring entries.

Before upgrade or downgrade, close the app and preserve **both** data and the
matching keyring securely. Retain the previous package and source/manifest.
`pacman -U /path/to/previous.pkg.tar.zst` rolls back binaries, not schemas or
keys. Do not assume older binaries can read newer data; use a separate synthetic
profile first, and restore a matching backup only through the documented app
recovery path. Never delete data/keyring to bypass startup errors.

CI uploads one experimental artifact. The Release workflow includes its Arch
package and bundle in the rolling preview after all three platform builds for
the same master commit succeed. For a formal release, push an existing-version
`v<major>.<minor>.<patch>` tag, wait for its three platform builds, then manually
dispatch the Release workflow with that tag. Both paths include renamed Linux
assets, SHA256SUMS and VALIDATION.md; the latter lists system runtime dependencies
and experimental limitations. The bundle is not a self-contained installer.
Local packaging tests, an isolated installation/Xvfb startup, CI execution and physical
Wayland/X11/audio/keyring/schema acceptance are separate evidence. Real hardware,
upgrade/downgrade schemas and licensing remain release gates; see DEVELOPMENT.md.

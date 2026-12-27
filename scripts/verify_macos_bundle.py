#!/usr/bin/env python3
"""Check bundle architectures, Rust exports, and relocatable native dependencies."""
from concurrent.futures import ThreadPoolExecutor
import pathlib
import plistlib
import subprocess
import sys

app = pathlib.Path(sys.argv[1]).resolve()
architecture = sys.argv[2]
required = {'x64': {'x86_64'}, 'arm64': {'arm64'}, 'universal': {'x86_64', 'arm64'}}[architecture]
core = app / 'Contents/Frameworks/libfqapi_core.dylib'
if not core.is_file():
    raise SystemExit('Missing Rust core')
for arch in required:
    exports = subprocess.check_output(['nm', '-arch', arch, '-gU', str(core)], text=True)
    for symbol in ('fq_desktop_media_open', 'fq_desktop_media_close', 'fq_desktop_media_free'):
        if symbol not in exports:
            raise SystemExit(f'Missing native media export for {arch}: {symbol}')
with (app / 'Contents/Info.plist').open('rb') as info_file:
    info = plistlib.load(info_file)
icon = info.get('CFBundleIconFile')
if icon not in ('AppIcon', 'AppIcon.icns') or not (app / 'Contents/Resources/AppIcon.icns').is_file():
    raise SystemExit('Missing branded macOS app icon')
if not (app / 'Contents/MacOS/fqapp').is_file():
    raise SystemExit('Missing app executable')
# Verify what was signed, not just the source plist. An ad-hoc signature can
# be valid on disk while claiming an entitlement that requires provisioning.
entitlements = plistlib.loads(subprocess.check_output(
    ['codesign', '--display', '--entitlements', '-', '--xml', str(app)]
))
if entitlements.get('com.apple.security.app-sandbox') is not True:
    raise SystemExit('Packaged app is missing the App Sandbox entitlement')
if 'keychain-access-groups' in entitlements:
    raise SystemExit('Ad-hoc app cannot claim keychain-access-groups')
if not any((app / 'Contents/Frameworks').glob('*[Mm]pv*.framework')):
    raise SystemExit('Missing mpv framework')


def verify_binary(binary):
    kind = subprocess.check_output(
        ['file', '-b', str(binary)], text=True, errors='replace'
    )
    if 'Mach-O' not in kind:
        return 0
    actual = set(
        subprocess.check_output(
            ['lipo', '-archs', str(binary)], text=True, errors='replace'
        ).split()
    )
    if actual != required:
        raise SystemExit(f'Unexpected slices in {binary.name}: {actual}; expected {required}')
    dependencies = subprocess.check_output(
        ['otool', '-L', str(binary)], text=True, errors='replace'
    ).splitlines()[1:]
    for dependency in dependencies:
        if not dependency.startswith(('\t', ' ')):
            continue
        name = dependency.strip().split(' (', 1)[0]
        if name.startswith('/') and not name.startswith(('/usr/lib/', '/System/Library/')):
            raise SystemExit(f'Nonportable dependency in {binary.name}: {name}')
    return 1


# The signed bundle is read-only here. Consume every result so any failed
# file, lipo or otool invocation still fails the verification on either host.
files = (path for path in (app / 'Contents').rglob('*')
         if path.is_file() and not path.is_symlink())
with ThreadPoolExecutor(max_workers=4) as pool:
    count = sum(pool.map(verify_binary, files))
print(f'Validated {count} Mach-O files for {architecture}, including Rust media exports')

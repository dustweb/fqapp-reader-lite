# flutter_tts 4.2.5 without Windows registration

Source: <https://pub.dev/packages/flutter_tts/versions/4.2.5>

Upstream archive SHA256:
`ce5eb209b40e95f2f4a1397116c87ab2fcdff32257d04ed7a764e75894c03775`

The application uses this path dependency because Flutter discovers native
plugins from each dependency's `pubspec.yaml`. Disabling the Dart API does not
prevent the upstream Windows plugin from activating WinRT objects during native
registration, before the user requests narration (issue #581).

The only functional change to the upstream package is removing the `windows`
entry from `flutter.plugin.platforms`. Its description no longer lists Windows.
The Dart library and Android, iOS, and macOS implementations are copied unchanged.
Linux continues to use the application's independent Speech Dispatcher adapter.
Upstream Windows sources, examples, and development-only files are omitted.
The upstream MIT license is retained in `LICENSE`.

To refresh this copy, obtain and verify a specific upstream archive, replace
`lib/`, `android/`, `ios/`, and `macos/` with that archive's files, retain its
license, and reapply the Windows platform declaration removal to its manifest.
Update this provenance and the application lockfile. Do not reformat or patch
the retained platform implementations as part of this Windows mitigation.

After `flutter pub get`, verify that Windows generated plugin registration and
CMake contain no `flutter_tts`, and inspect the built portable ZIP for absence
of `flutter_tts_plugin.dll`. Also verify that Android, iOS, macOS, and web remain
declared in this manifest. Do not hand-edit generated registrants or remove a
DLL after packaging: those approaches leave the build or loader dependency in
place and are not the source of truth.

This is Windows-only mitigation, not a repair of the upstream WinRT failure.
Restoring Windows system narration requires a separate reviewed change after
validation on the affected machine. Refs #581.

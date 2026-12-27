"""APK signature classification, with external SDK commands isolated."""
import argparse
import importlib.util
from pathlib import Path
import struct
import tempfile
import unittest
from unittest import mock
import zipfile


ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("apk_verifier", ROOT / "scripts/verify_android_apk.py")
verifier = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(verifier)
MISSING_MANIFEST = "DOES NOT VERIFY\nERROR: Missing META-INF/MANIFEST.MF\n"


class SignatureClassificationTest(unittest.TestCase):
    def test_update_paths(self):
        resources = 'resource 0x7f001234 com.fqapp.fqapp:xml/update_paths: t=0x03\n  (string8) "res/a.xml"\n'
        self.assertEqual(verifier.update_paths_resource(resources), 'res/a.xml')
        with self.assertRaises(verifier.VerificationError):
            verifier.update_paths_resource(resources * 2)
        tree = '''E: paths (line=1)
  E: cache-path (line=2)
    A: name="updates" (Raw: "updates")
    A: path="apk-updates/" (Raw: "apk-updates/")
'''
        verifier.verify_update_paths(tree)
        for invalid in (tree.replace('apk-updates/', 'other-cache/'), tree + '  E: files-path',
                        tree.replace('cache-path', 'files-path'), tree.replace('updates', 'other')):
            with self.assertRaises(verifier.VerificationError):
                verifier.verify_update_paths(invalid)

    def test_update_overlay(self):
        tree = """  E: manifest (line=1)
    A: package="com.fqapp.fqapp"
    E: uses-permission (line=2)
      A: android:name(0x01010003)="android.permission.REQUEST_INSTALL_PACKAGES"
    E: application (line=3)
      E: service (line=4)
        A: android:name(0x01010003)="com.fqapp.fqapp.UpdateDownloadService"
        A: android:exported(0x01010010)=(type 0x12)0x0
        A: android:stopWithTask(0x0101036a)=(type 0x12)0xffffffff
        A: android:foregroundServiceType(0x01010599)=(type 0x11)0x1
      E: provider (line=4)
        A: android:name(0x01010003)="androidx.core.content.FileProvider"
        A: android:exported(0x01010010)=(type 0x12)0x0
        A: android:authorities(0x01010018)="com.fqapp.fqapp.updates"
        A: android:grantUriPermissions(0x0101001b)=(type 0x12)0xffffffff
        E: meta-data (line=9)
          A: android:name(0x01010003)="android.support.FILE_PROVIDER_PATHS"
          A: android:resource(0x01010025)=@0x7f020000
      E: provider (line=10)
        A: android:name(0x01010003)="other"
"""
        resources = 'spec resource 0x7f020000 com.fqapp.fqapp:xml/update_paths: flags=0x0'
        required = ('INTERNET', 'ACCESS_NETWORK_STATE', 'FOREGROUND_SERVICE',
                    'FOREGROUND_SERVICE_DATA_SYNC', 'WAKE_LOCK', 'POST_NOTIFICATIONS')
        permissions = ''.join('    E: uses-permission (line=2)\n'
                              f'      A: android:name(0x01010003)="android.permission.{name}"\n'
                              for name in required)
        tree = tree.replace('    E: application', permissions + '    E: application')
        verifier.verify_update_manifest(tree, resources, True)
        for name in required:
            with self.subTest(name=name), self.assertRaisesRegex(verifier.VerificationError, name):
                verifier.verify_update_manifest(tree.replace(f'.{name}"', '.INVALID"'), resources, True)
        capped = tree.replace('.WAKE_LOCK"', '.WAKE_LOCK"\n      A: android:maxSdkVersion=32')
        with self.assertRaisesRegex(verifier.VerificationError, 'WAKE_LOCK'):
            verifier.verify_update_manifest(capped, resources, True)
        verifier.verify_update_manifest('E: manifest\n  E: application', '', False)
        verifier.verify_update_manifest(tree.replace('  ', '    ').replace('(type 0x12)0x0', 'false')
                                        .replace('(type 0x12)0xffffffff', 'true'), resources, True)
        with self.assertRaises(verifier.VerificationError):
            verifier.verify_update_manifest(tree.replace('uses-permission', 'meta-data'), resources, True)
        with self.assertRaises(verifier.VerificationError):
            verifier.verify_update_manifest(tree, resources, False)
        for value in ['REQUEST_INSTALL_PACKAGES', 'FileProvider', '7f020000', 'exported',
                      'UpdateDownloadService', 'stopWithTask', 'foregroundServiceType']:
            with self.assertRaises(verifier.VerificationError):
                verifier.verify_update_manifest(tree.replace(value, 'invalid'), resources, True)

    def run_verifier(self, output=MISSING_MANIFEST, material=None, abi=None,
                     fixture_abi=None):
        with tempfile.TemporaryDirectory(prefix="fqapp-apk-signature-") as temporary:
            root = Path(temporary)
            apk = root / "fixture.apk"
            verify_abi = abi or "arm64-v8a"
            required = verifier.REQUIRED_LIBRARIES_BY_ABI[fixture_abi or verify_abi]
            with zipfile.ZipFile(apk, "w") as archive:
                for name in required:
                    archive.writestr(name, b"native fixture; ELF checker is isolated")
                if material == "v1":
                    archive.writestr("META-INF/CERT.SF", b"broken signature fixture")
            if material == "v2":
                raw = apk.read_bytes()
                with zipfile.ZipFile(apk) as archive:
                    central = archive.start_dir
                # Even an invalid block must not be treated as unsigned.
                block = struct.pack("<Q", 24) * 2 + b"APK Sig Block 42"
                raw = bytearray(raw[:central] + block + raw[central:])
                struct.pack_into("<I", raw, len(raw) - 22 + 16, central + len(block))
                apk.write_bytes(raw)
            tools = root / "tools"
            (tools / "lib").mkdir(parents=True)
            (tools / "lib/apksigner.jar").touch()
            report_dir = root / "report"
            report_dir.mkdir()
            args = argparse.Namespace(apk=str(apk), build_tools=str(tools),
                                      abi=verify_abi,
                                      allow_unsigned=True, expected_signer_sha256=None,
                                      expected_version_name=None, updates=None)
            report = {"checks": {}}

            def command(_arguments, _directory, name, **_kwargs):
                if name == "apksigner.log":
                    return output
                if name == "aapt-badging.log":
                    return "package: name='com.fqapp.fqapp' versionCode='127' versionName='1.0.122'\n"
                return "fixture SDK command succeeded\n"

            with mock.patch.object(verifier, "executable", return_value="fixture-tool"), \
                    mock.patch.object(verifier, "run_logged", side_effect=command):
                verifier.verify(args, report_dir, report)
            return report

    def test_gradle_unsigned_missing_manifest_is_recognized(self):
        report = self.run_verifier()
        self.assertEqual(report["status"], "passed")
        self.assertFalse(report["signature"]["signed"])

    def test_armeabi_v7a_apk_verifies_with_its_own_abi(self):
        report = self.run_verifier(abi="armeabi-v7a")
        self.assertEqual(report["status"], "passed")
        self.assertEqual(report["abi"], "armeabi-v7a")

    def test_arm64_apk_rejected_under_armeabi_v7a(self):
        # An ARM64 APK verified as 32-bit must fail: its native libraries
        # live under lib/arm64-v8a, not lib/armeabi-v7a.
        with self.assertRaises(verifier.VerificationError):
            self.run_verifier(abi="armeabi-v7a", fixture_abi="arm64-v8a")

    def test_missing_manifest_does_not_hide_broken_v1_signature(self):
        with self.assertRaises(verifier.VerificationError):
            self.run_verifier(material="v1")

    def test_missing_manifest_does_not_hide_broken_signing_block(self):
        with self.assertRaises(verifier.VerificationError):
            self.run_verifier(material="v2")

    def test_unknown_diagnostics_do_not_mean_unsigned(self):
        for output in ["", "DOES NOT VERIFY\nERROR: digest mismatch\n",
                       MISSING_MANIFEST + "ERROR: malformed signing block\n"]:
            with self.subTest(output=output), self.assertRaises(verifier.VerificationError):
                self.run_verifier(output=output)


if __name__ == "__main__":
    unittest.main()
